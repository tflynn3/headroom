import Foundation

/// Stopping the growth beats cleaning it up. These are ready to paste.
public struct AgentRule: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var why: String
    public var where_: String
    public var text: String
}

public enum AgentRules {
    public static func all(home: String = NSHomeDirectory()) -> [AgentRule] {
        [
            AgentRule(
                id: "agents", title: "Disk rules for coding agents",
                why: "Each agent run can leave behind a separate copy of its build outputs.",
                where_: "AGENTS.md (Codex) or ~/.claude/CLAUDE.md (Claude Code)",
                text: """
                ## Disk hygiene
                - Before large builds, test matrices or downloads, run `headroom status`. If it exits with code 2, stop and say space is low.
                - Reuse one Bazel output root. Never make a new --output_user_root or --output_base per test or scenario. If a test truly needs isolation, delete that folder as soon as it finishes.
                - Keep each task's build outputs and test databases in one folder and delete it when the task ends, keeping only the evidence that was asked for.
                - Stop what you start: port-forwards, dev servers, headless browsers and VMs.
                - Retry loops back off and give up after a limit. Cap or rotate logs.
                - Reuse an existing Colima VM or kind cluster. Remove any you create with `colima delete --data <profile>`.
                - Push or bundle commits before removing a workspace. Never delete one with unpushed work.
                - Say where large downloads (models, datasets) go, and remove them when the task no longer needs them.
                """),
            AgentRule(
                id: "bazel", title: "One Bazel output root, with a size cap",
                why: "Separate roots each hold Bazel, its repositories and its outputs. The disk cache flags were checked on Bazel 8.4 and 9.2.",
                where_: "~/.bazelrc",
                text: """
                startup --output_user_root=\(home)/.cache/bazel-root
                common --repository_cache=\(home)/.cache/bazel-repo
                build --disk_cache=\(home)/.cache/bazel-disk
                build --experimental_disk_cache_gc_max_size=20G
                """),
            AgentRule(
                id: "retry", title: "A retry loop that can't fill the disk",
                why: "Repeated port-forward failures can fill a log with identical errors.",
                where_: "Any reconnect script",
                text: """
                delay = 2
                while not stopping:
                    started = time.time()
                    subprocess.run(command)
                    if stopping:
                        break
                    # Reset after a healthy run; otherwise back off to once every 5 minutes.
                    delay = 2 if time.time() - started > 60 else min(delay * 2, 300)
                    time.sleep(delay)
                """),
            AgentRule(
                id: "weekly", title: "Weekly tidy-up",
                why: "These are the tools' own cleaners, so they keep what is still in use.",
                where_: "Terminal",
                text: """
                go clean -cache          # Go also trims entries unused for 5 days
                uv cache prune           # drops cache entries nothing uses
                brew cleanup --prune=30  # downloads older than 30 days
                docker system prune      # stopped containers, dangling images
                colima ssh -- sudo fstrim -a   # give freed VM space back to macOS
                """),
        ]
    }
}
