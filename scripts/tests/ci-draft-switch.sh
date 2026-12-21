#!/usr/bin/env bash
# One run-pipeline gate decides whether every run does the work (#632, the
# owner's decision of 2026-12-17).
#
# A draft pull request without the label `run-pipeline:true` takes no runner
# except `run-pipeline` itself and `ci-ok`, and `ci-ok` FAILS naming why: a
# skipped required check reads to GitHub as passing, so a draft that skipped
# every job read as green. The label runs a draft's whole pipeline, so a draft's
# red commit can be shown red before its fix; marking it ready runs everything.
# Every label event starts a run, and the extra runs are accepted.
#
# The one decision is jobs.run-pipeline, on every event with no `if` and no
# `needs`, publishing outputs.run from its `decide` step. Every other job needs
# run-pipeline and is gated on `needs.run-pipeline.outputs.run == 'true'`
# (adding its own condition with `&&`); ci-ok keeps `if: always()`, needs
# run-pipeline, passes its answer as RUN and fails when the pipeline did not
# run.
#
#   bash scripts/tests/ci-draft-switch.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CI="$REPO/.github/workflows/ci.yml"

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1" >&2; fails=$((fails + 1)); }

[ -f "$CI" ] || { echo "FAIL  .github/workflows/ci.yml is missing" >&2; exit 1; }

if ! ruby -ryaml - "$CI" <<'RUBY'
require 'yaml'
document = YAML.safe_load(File.read(ARGV[0]), aliases: true)
fails = 0
ok = ->(msg) { puts "  ok   #{msg}" }
fail = ->(msg) { puts "FAIL  #{msg}"; fails += 1 }
abort "ci.yml is not a YAML mapping" unless document.is_a?(Hash)

on = document.key?(true) ? document[true] : document["on"]
pr = on.is_a?(Hash) ? on["pull_request"] : nil
types = pr.is_a?(Hash) && pr["types"].is_a?(Array) ? pr["types"].map(&:to_s) : []
%w[opened synchronize reopened ready_for_review converted_to_draft labeled unlabeled].each do |type|
  if types.include?(type)
    ok.call("pull_request.types names #{type}")
  else
    fail.call("pull_request.types does not name #{type} (it names: #{types.join(' ')})")
  end
end

jobs = document["jobs"]
unless jobs.is_a?(Hash)
  fail.call("ci.yml has no jobs mapping")
  exit 1
end

gate = jobs["run-pipeline"]
if gate.nil?
  fail.call("jobs.run-pipeline is missing: one job must decide whether the run does the work")
elsif !gate.is_a?(Hash)
  fail.call("jobs.run-pipeline is not a mapping")
else
  ok.call("jobs.run-pipeline exists")
  if gate.key?("if") || gate.key?("needs")
    fail.call("jobs.run-pipeline must run on every event with no if: and no needs:")
  else
    ok.call("jobs.run-pipeline runs on every event with no if: and no needs:")
  end
  if gate.fetch("outputs", {}).is_a?(Hash) &&
     gate.fetch("outputs", {}).fetch("run", nil).to_s.include?("steps.decide.outputs.run")
    ok.call("jobs.run-pipeline publishes its decide answer as outputs.run")
  else
    fail.call("jobs.run-pipeline outputs.run is not steps.decide.outputs.run")
  end
  decide = Array(gate["steps"]).find { |s| s.is_a?(Hash) && s["id"] == "decide" }
  if decide
    ok.call("jobs.run-pipeline has its decide step")
    env = decide["env"].is_a?(Hash) ? decide["env"] : {}
    if env.values.map(&:to_s).any? { |v| v.include?("'run-pipeline:true'") }
      ok.call("the decide step reads the run-pipeline:true label")
    else
      fail.call("the decide step does not read 'run-pipeline:true'")
    end
  else
    fail.call("jobs.run-pipeline has no step id: decide")
  end
end

required = %w[changes scripts library-tests test ci-ok]
required.each do |name|
  fail.call("ci.yml has no jobs.#{name}") unless jobs.key?(name)
end
jobs.each do |name, body|
  next if name == "run-pipeline" || !body.is_a?(Hash)
  needs = body["needs"]
  needs = needs.is_a?(Array) ? needs : (needs.nil? ? [] : [needs])
  cond = body["if"].to_s
  compact = cond.gsub(/\s+/, "")
  if name == "ci-ok"
    if needs.include?("run-pipeline")
      ok.call("jobs.ci-ok needs run-pipeline")
    else
      fail.call("jobs.ci-ok does not need run-pipeline")
    end
    if cond.strip == "always()"
      ok.call("jobs.ci-ok is if: always()")
    else
      fail.call("jobs.ci-ok is not if: always() (if: #{cond.inspect})")
    end
    if compact.include?("github.event.pull_request.draft")
      fail.call("jobs.ci-ok is gated on a draft; a skipped required check reads as passing")
    else
      ok.call("jobs.ci-ok does not skip a draft")
    end
    strings = []
    walk = lambda do |node|
      case node
      when String then strings << node
      when Array then node.each { |n| walk.call(n) }
      when Hash then node.each_value { |n| walk.call(n) }
      end
    end
    walk.call(body["steps"])
    if strings.any? { |s| s.include?("needs.run-pipeline.outputs.run") }
      ok.call("jobs.ci-ok reads the run-pipeline answer and fails a draft that did not run")
    else
      fail.call("jobs.ci-ok does not read needs.run-pipeline.outputs.run")
    end
    step = Array(body["steps"]).find do |s|
      s.is_a?(Hash) && s["run"].to_s.include?("check-ci-results.sh")
    end
    if step
      env = step["env"].is_a?(Hash) ? step["env"] : {}
      unless env["RUN"] == "${{ needs.run-pipeline.outputs.run }}"
        fail.call("jobs.ci-ok gate step has no RUN from needs.run-pipeline.outputs.run")
      else
        ok.call("jobs.ci-ok passes the run-pipeline answer as RUN")
      end
      unless step["run"].to_s.include?('"$RUN"')
        fail.call("jobs.ci-ok gate step does not pass $RUN to check-ci-results.sh")
      else
        ok.call("jobs.ci-ok passes $RUN to check-ci-results.sh")
      end
    else
      fail.call("jobs.ci-ok has no step running check-ci-results.sh")
    end
  else
    if needs.include?("run-pipeline")
      ok.call("jobs.#{name} needs run-pipeline")
    else
      fail.call("jobs.#{name} does not need run-pipeline")
    end
    want = "needs.run-pipeline.outputs.run == 'true'"
    gated = cond.strip == want ||
            (cond.strip.start_with?("(#{want}) && ") && cond.strip.end_with?(")"))
    if gated
      ok.call("jobs.#{name} is gated on the run-pipeline answer")
    else
      fail.call("jobs.#{name} is not gated on `if: #{want}` or `(#{want}) && ...` (if: #{cond.inspect})")
    end
    if compact.include?("github.event_name") || compact.include?("pull_request.draft")
      fail.call("jobs.#{name} keeps an event or draft condition instead of the one gate")
    end
  end
end

exit(fails.zero? ? 0 : 1)
RUBY
then
    fails=$((fails + 1))
fi

# The decide step, executed exactly as the runner runs it, for every event.
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
decide_script="$(ruby -ryaml -e '
    begin
        doc = YAML.safe_load(File.read(ARGV[0]), aliases: true)
        job = doc.fetch("jobs").fetch("run-pipeline")
        step = job.fetch("steps").find { |s| s["id"] == "decide" }
        print step.fetch("run")
    rescue StandardError
    end
' "$CI" 2>/dev/null)"

decide() { # event draft labelled -> prints run=
    local event="$1" draft="$2" labelled="$3" dir out summary
    dir="$(mktemp -d "$sandbox/decide.XXXXXX")" || return 1
    out="$dir/output"
    summary="$dir/summary"
    : > "$out"
    : > "$summary"
    if ! EVENT="$event" DRAFT="$draft" LABELLED="$labelled" \
        GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$summary" \
        bash -e -c "$decide_script" >/dev/null 2>&1; then
        return 1
    fi
    awk -F= '$1 == "run" { value = $2 } END { print value }' "$out"
}

check_decide() { # label event draft labelled want
    local label="$1" event="$2" draft="$3" labelled="$4" want="$5" got
    if ! got="$(decide "$event" "$draft" "$labelled")"; then
        bad "$label: the decide step failed"
        return
    fi
    if [ "$got" = "$want" ]; then
        ok "$label"
    else
        bad "$label: run=$got, wanted $want"
    fi
}

if [ -z "$decide_script" ]; then
    bad "jobs.run-pipeline has no decide script to execute"
else
    check_decide 'a draft without run-pipeline:true does not run the pipeline' \
        pull_request true false false
    check_decide 'a draft with run-pipeline:true runs the pipeline' \
        pull_request true true true
    check_decide 'a ready pull request runs the pipeline' \
        pull_request false false true
    check_decide 'a push runs the pipeline' push '' false true
    check_decide 'a merge group runs the pipeline' merge_group '' false true
    check_decide 'a dispatch runs the pipeline' workflow_dispatch '' false true
fi

# A draft without the label is red in ci-ok, naming why, not green on skip.
out="$(bash "$REPO/scripts/check-ci-results.sh" \
    "success success skipped skipped skipped" true false 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && [[ "$out" == *draft* ]] && [[ "$out" == *run-pipeline:true* ]]; then
    ok "ci-ok fails a draft that skipped every job, naming the label"
else
    bad "ci-ok did not fail a draft naming why (exit $rc: $out)"
fi

if [ "$fails" -gt 0 ]; then
    echo "ci-draft-switch: $fails check(s) failed" >&2
    exit 1
fi
echo "ci-draft-switch: all checks passed"
