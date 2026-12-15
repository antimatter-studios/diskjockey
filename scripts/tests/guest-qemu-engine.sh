#!/usr/bin/env bash
# Guest jobs select the QEMU engine explicitly and carry no retired setup (#637).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO" || exit 1
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

git grep -niE 'va[g]rant|box-cache-ke[y]' -- .github chores.yml scripts fs-linux-test-harness.toml
case $? in
    0) fail "remove retired guest setup and box caches" ;;
    1) ok "no retired guest setup or box caches" ;;
    *) fail "could not search for retired guest setup" ;;
esac

if ruby -ryaml -r"$REPO/scripts/ci-step-text.rb" <<'RUBY'
# The harness setup, direct VM commands, and the XFS chore identify guest
# jobs. Expanding shell steps also finds the harness in repository wrappers.
guest_command = %r{fs-linux-test-harness/scripts/(?:ci-setup-linux|vm)\.sh\b|\$harness/scripts/vm\.sh\b|\btest:xfs-mutations-vm\b}

def guest_step?(step, guest_command, visited = [])
  return true if CiStepText.expanded(step, Dir.pwd).match?(guest_command)

  action = step["uses"].to_s
  return false unless action.start_with?("./")
  action = File.expand_path(action)
  return false if visited.include?(action)

  file = %w[action.yml action.yaml].map { |name| File.join(action, name) }.find { |path| File.file?(path) }
  return false unless file

  definition = YAML.safe_load_file(file, aliases: true)
  Array(definition.dig("runs", "steps")).any? do |nested_step|
    guest_step?(nested_step, guest_command, visited + [action])
  end
end

problems = []
Dir.glob(".github/workflows/*.{yml,yaml}").each do |file|
  workflow = YAML.safe_load_file(file, aliases: true)
  workflow.fetch("jobs", {}).each do |id, job|
    guest_steps = Array(job["steps"]).select { |step| guest_step?(step, guest_command) }
    next if guest_steps.empty?

    engine = workflow.fetch("env", {}).merge(job.fetch("env", {}))["FLTH_ENGINE"]
    if engine != "qemu"
      problems << "#{file}: #{id} needs FLTH_ENGINE: qemu at workflow or job scope"
    elsif guest_steps.any? { |step| step.fetch("env", {}).fetch("FLTH_ENGINE", engine) != "qemu" }
      problems << "#{file}: #{id} overrides FLTH_ENGINE in a guest step"
    end
  end
end
puts problems
exit problems.empty?
RUBY
then
    ok "harness guest jobs select QEMU"
else
    fail "harness guest jobs must select QEMU"
fi

[ "$fails" -ne 0 ] || echo 'guest-qemu-engine: all checks passed'
exit $(( fails > 0 ))
