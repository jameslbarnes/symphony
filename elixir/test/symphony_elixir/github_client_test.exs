defmodule SymphonyElixir.GithubClientTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.Github.Client, as: GithubClient

  test "normalizes GitHub issues into Symphony issue records" do
    issue =
      GithubClient.normalize_issue_for_test(
        %{
          "number" => 42,
          "title" => "Build slot lifecycle",
          "body" => "Implement the LongLive slot lifecycle.",
          "state" => "open",
          "html_url" => "https://github.com/jameslbarnes/easel-agent-sdk/issues/42",
          "labels" => [%{"name" => "P1"}, %{"name" => "Runtime"}],
          "assignees" => [%{"login" => "jameslbarnes"}],
          "created_at" => "2026-05-06T12:00:00Z",
          "updated_at" => "2026-05-06T12:05:00Z"
        },
        "jameslbarnes"
      )

    assert issue.id == "42"
    assert issue.identifier == "GH-42"
    assert issue.title == "Build slot lifecycle"
    assert issue.description == "Implement the LongLive slot lifecycle."
    assert issue.state == "open"
    assert issue.priority == 1
    assert issue.labels == ["p1", "runtime"]
    assert issue.assignee_id == "jameslbarnes"
    assert issue.assigned_to_worker
    assert issue.created_at == ~U[2026-05-06 12:00:00Z]
    assert issue.updated_at == ~U[2026-05-06 12:05:00Z]
  end

  test "normalization ignores pull requests from the issues endpoint" do
    assert is_nil(
             GithubClient.normalize_issue_for_test(%{
               "number" => 7,
               "title" => "A pull request",
               "pull_request" => %{"url" => "https://api.github.com/repos/o/r/pulls/7"}
             })
           )
  end

  test "github tracker config resolves token, endpoint, and adapter" do
    old_token = System.get_env("GITHUB_TOKEN")

    try do
      System.put_env("GITHUB_TOKEN", "gh-test-token")

      File.write!(
        Workflow.workflow_file_path(),
        """
        ---
        tracker:
          kind: github
          owner: jameslbarnes
          repo: easel-agent-sdk
          api_key: $GITHUB_TOKEN
          active_states: ["open"]
          terminal_states: ["closed"]
        workspace:
          root: #{Path.join(System.tmp_dir!(), "symphony_github_test_workspaces")}
        ---

        Work on GitHub issue {{ issue.identifier }}.
        """
      )

      WorkflowStore.force_reload()

      settings = Config.settings!()
      assert settings.tracker.kind == "github"
      assert settings.tracker.owner == "jameslbarnes"
      assert settings.tracker.repo == "easel-agent-sdk"
      assert settings.tracker.api_key == "gh-test-token"
      assert settings.tracker.endpoint == "https://api.github.com"
      assert Config.validate!() == :ok
      assert Tracker.adapter() == SymphonyElixir.Github.Adapter
    after
      restore_env("GITHUB_TOKEN", old_token)
    end
  end
end
