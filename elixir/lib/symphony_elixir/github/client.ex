defmodule SymphonyElixir.Github.Client do
  @moduledoc """
  Thin GitHub Issues REST client for polling candidate work.
  """

  require Logger

  alias SymphonyElixir.{Config, Linear.Issue}

  @issue_page_size 100
  @max_error_body_log_bytes 1_000

  @spec fetch_candidate_issues() :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_candidate_issues do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker_config(tracker),
         {:ok, states} <- normalize_states(tracker.active_states) do
      fetch_issues_for_states(tracker, states)
    end
  end

  @spec fetch_issues_by_states([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states(state_names) when is_list(state_names) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker_config(tracker),
         {:ok, states} <- normalize_states(state_names) do
      fetch_issues_for_states(tracker, states)
    end
  end

  @spec fetch_issue_states_by_ids([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issue_states_by_ids(issue_ids) when is_list(issue_ids) do
    tracker = Config.settings!().tracker
    issue_ids = Enum.uniq(issue_ids)

    with :ok <- validate_tracker_config(tracker) do
      issue_ids
      |> Enum.reduce_while({:ok, []}, fn issue_id, {:ok, acc} ->
        case fetch_issue_by_number(tracker, issue_id) do
          {:ok, nil} -> {:cont, {:ok, acc}}
          {:ok, issue} -> {:cont, {:ok, [issue | acc]}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, issues} -> {:ok, Enum.reverse(issues)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @spec create_comment(String.t(), String.t()) :: :ok | {:error, term()}
  def create_comment(issue_id, body) when is_binary(issue_id) and is_binary(body) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker_config(tracker),
         {:ok, _response} <-
           request_json(:post, issue_comments_path(tracker, issue_id), %{"body" => body}) do
      :ok
    end
  end

  @spec update_issue_state(String.t(), String.t()) :: :ok | {:error, term()}
  def update_issue_state(issue_id, state_name)
      when is_binary(issue_id) and is_binary(state_name) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker_config(tracker),
         {:ok, github_state} <- github_state_name(state_name),
         {:ok, _response} <-
           request_json(:patch, issue_path(tracker, issue_id), %{"state" => github_state}) do
      :ok
    end
  end

  @doc false
  @spec normalize_issue_for_test(map(), String.t() | nil) :: Issue.t() | nil
  def normalize_issue_for_test(issue, assignee \\ nil) when is_map(issue) do
    normalize_issue(issue, assignee)
  end

  defp fetch_issues_for_states(tracker, states) when is_list(states) do
    states
    |> Enum.reduce_while({:ok, []}, fn state, {:ok, acc} ->
      case fetch_issues_for_state(tracker, state, 1, []) do
        {:ok, issues} -> {:cont, {:ok, Enum.reverse(issues, acc)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, issues} ->
        {:ok, sort_issues(Enum.reverse(issues))}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_issues_for_state(tracker, state, page, acc) do
    params =
      [
        state: state,
        per_page: @issue_page_size,
        page: page,
        sort: "created",
        direction: "asc"
      ]
      |> maybe_put_labels(tracker.labels)

    with {:ok, response} <- request_json(:get, issues_path(tracker), nil, params: params),
         true <- is_list(response) do
      issues =
        response
        |> Enum.map(&normalize_issue(&1, tracker.assignee))
        |> Enum.reject(&is_nil/1)

      next_acc = Enum.reverse(issues, acc)

      if length(response) < @issue_page_size do
        {:ok, Enum.reverse(next_acc)}
      else
        fetch_issues_for_state(tracker, state, page + 1, next_acc)
      end
    else
      false -> {:error, :github_unknown_payload}
      {:error, reason} -> {:error, reason}
    end
  end

  defp fetch_issue_by_number(tracker, issue_id) do
    with {:ok, response} <- request_json(:get, issue_path(tracker, issue_id), nil) do
      {:ok, normalize_issue(response, tracker.assignee)}
    end
  end

  defp normalize_issue(%{"pull_request" => _pull_request}, _assignee), do: nil

  defp normalize_issue(issue, assignee) when is_map(issue) do
    labels = normalize_labels(issue["labels"] || [])
    number = issue["number"]

    %Issue{
      id: number_to_string(number),
      identifier: "GH-#{number}",
      title: issue["title"],
      description: issue["body"],
      priority: priority_from_labels(labels),
      state: normalize_state(issue["state"]),
      branch_name: nil,
      url: issue["html_url"],
      assignee_id: assignee_id(issue["assignees"] || []),
      labels: labels,
      blocked_by: [],
      assigned_to_worker: assigned_to_worker?(issue["assignees"] || [], assignee),
      created_at: parse_datetime(issue["created_at"]),
      updated_at: parse_datetime(issue["updated_at"])
    }
  end

  defp normalize_issue(_issue, _assignee), do: nil

  defp request_json(method, path, body, opts \\ []) do
    tracker = Config.settings!().tracker
    request_fun = Keyword.get(opts, :request_fun, &request/4)
    request_opts = Keyword.drop(opts, [:request_fun])

    with {:ok, headers} <- github_headers(tracker),
         {:ok, %{status: status, body: response_body}} when status in 200..299 <-
           request_fun.(method, github_url(tracker, path), headers, request_options(body, request_opts)) do
      {:ok, response_body}
    else
      {:ok, response} ->
        Logger.error(
          "GitHub request failed status=#{response.status} body=" <>
            summarize_error_body(Map.get(response, :body))
        )

        {:error, {:github_api_status, response.status}}

      {:error, reason} ->
        Logger.error("GitHub request failed: #{inspect(reason)}")
        {:error, {:github_api_request, reason}}
    end
  end

  defp request(method, url, headers, opts) do
    Req.request(
      Keyword.merge(
        [
          method: method,
          url: url,
          headers: headers,
          connect_options: [timeout: 30_000]
        ],
        opts
      )
    )
  end

  defp request_options(nil, opts), do: opts
  defp request_options(body, opts), do: Keyword.put(opts, :json, body)

  defp validate_tracker_config(%{api_key: nil}), do: {:error, :missing_github_token}
  defp validate_tracker_config(%{owner: owner}) when owner in [nil, ""], do: {:error, :missing_github_owner}
  defp validate_tracker_config(%{repo: repo}) when repo in [nil, ""], do: {:error, :missing_github_repo}
  defp validate_tracker_config(_tracker), do: :ok

  defp github_headers(%{api_key: nil}), do: {:error, :missing_github_token}

  defp github_headers(%{api_key: token}) do
    {:ok,
     [
       {"Authorization", "Bearer #{token}"},
       {"Accept", "application/vnd.github+json"},
       {"X-GitHub-Api-Version", "2022-11-28"},
       {"User-Agent", "symphony-elixir"}
     ]}
  end

  defp github_url(tracker, path) do
    tracker.endpoint
    |> github_endpoint()
    |> Kernel.<>(path)
  end

  defp github_endpoint(nil), do: "https://api.github.com"
  defp github_endpoint(""), do: "https://api.github.com"
  defp github_endpoint(endpoint), do: String.trim_trailing(endpoint, "/")

  defp issues_path(tracker), do: "/repos/#{tracker.owner}/#{tracker.repo}/issues"
  defp issue_path(tracker, issue_id), do: issues_path(tracker) <> "/#{issue_number!(issue_id)}"
  defp issue_comments_path(tracker, issue_id), do: issue_path(tracker, issue_id) <> "/comments"

  defp issue_number!(issue_id) do
    issue_id
    |> to_string()
    |> String.trim_leading("#")
    |> String.trim_leading("GH-")
  end

  defp maybe_put_labels(params, labels) when is_list(labels) and labels != [] do
    Keyword.put(params, :labels, Enum.join(labels, ","))
  end

  defp maybe_put_labels(params, _labels), do: params

  defp normalize_states(states) when is_list(states) do
    states
    |> Enum.map(&github_state_name/1)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, state}, {:ok, acc} -> {:cont, {:ok, [state | acc]}}
      {:error, reason}, _acc -> {:halt, {:error, reason}}
    end)
    |> case do
      {:ok, normalized} -> {:ok, normalized |> Enum.uniq() |> Enum.reverse()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp github_state_name(state) when is_binary(state) do
    case String.downcase(state) do
      "open" -> {:ok, "open"}
      "todo" -> {:ok, "open"}
      "in progress" -> {:ok, "open"}
      "closed" -> {:ok, "closed"}
      "done" -> {:ok, "closed"}
      "cancelled" -> {:ok, "closed"}
      "canceled" -> {:ok, "closed"}
      other -> {:error, {:unsupported_github_issue_state, other}}
    end
  end

  defp github_state_name(state), do: github_state_name(to_string(state))

  defp normalize_state(state) when is_binary(state), do: String.downcase(state)
  defp normalize_state(_state), do: nil

  defp normalize_labels(labels) when is_list(labels) do
    labels
    |> Enum.map(&label_name/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.downcase/1)
  end

  defp label_name(%{"name" => name}) when is_binary(name), do: name
  defp label_name(name) when is_binary(name), do: name
  defp label_name(_label), do: nil

  defp priority_from_labels(labels) do
    Enum.find_value(labels, fn label ->
      case Regex.run(~r/^(?:p|priority[: -]?)([1-4])$/i, label) do
        [_match, priority] -> String.to_integer(priority)
        _ -> nil
      end
    end)
  end

  defp assignee_id([%{"login" => login} | _rest]) when is_binary(login), do: login
  defp assignee_id(_assignees), do: nil

  defp assigned_to_worker?(_assignees, nil), do: true
  defp assigned_to_worker?(_assignees, ""), do: true

  defp assigned_to_worker?(assignees, assignee) when is_list(assignees) and is_binary(assignee) do
    Enum.any?(assignees, fn
      %{"login" => login} when is_binary(login) -> String.downcase(login) == String.downcase(assignee)
      _ -> false
    end)
  end

  defp assigned_to_worker?(_assignees, _assignee), do: false

  defp parse_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  defp parse_datetime(_value), do: nil

  defp number_to_string(number) when is_integer(number), do: Integer.to_string(number)
  defp number_to_string(number) when is_binary(number), do: number
  defp number_to_string(number), do: to_string(number)

  defp sort_issues(issues) do
    Enum.sort_by(issues, fn issue ->
      {priority_rank(issue.priority), issue.created_at || ~U[9999-12-31 00:00:00Z], issue.identifier || ""}
    end)
  end

  defp priority_rank(priority) when is_integer(priority) and priority in 1..4, do: priority
  defp priority_rank(_priority), do: 5

  defp summarize_error_body(body) when is_binary(body) do
    body
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> truncate_error_body()
    |> inspect()
  end

  defp summarize_error_body(body) do
    body
    |> inspect(limit: 20, printable_limit: @max_error_body_log_bytes)
    |> truncate_error_body()
  end

  defp truncate_error_body(body) when is_binary(body) do
    if byte_size(body) > @max_error_body_log_bytes do
      binary_part(body, 0, @max_error_body_log_bytes) <> "...<truncated>"
    else
      body
    end
  end
end
