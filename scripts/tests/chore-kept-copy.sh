#!/usr/bin/env bash
#
# chore-kept-copy.sh — an outage of GitHub's release storage does not stop CI
# from installing the pinned chore (diskjockey#669).
#
# Every release asset is served by one host. When it answered HTTP 504 for
# minutes, jobs failed before testing anything, and no retry outlasts that.
# So ci.yml and release.yml keep the last tarball that matched its release's
# checksums.txt in actions/cache, and install that copy in an outage.
#
# This runs each workflow's own steps, from the one that downloads chore to
# the one that clones the siblings, in order and under the `if:` the runner
# would give them. A stub `curl` serves a fake release or answers 504, and a
# hash stands in for the cache service. Nothing here uses the network, and
# /usr/local/bin in a step is rewritten to a directory of the sandbox.
#
#   bash scripts/tests/chore-kept-copy.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
command -v ruby >/dev/null 2>&1 || {
    echo "FAIL  chore-kept-copy: ruby is required to read the workflows" >&2
    exit 1
}
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

mkdir -p "$sandbox/bin"
# $STUB/files holds the release. $STUB/down names what is not served, as
# `<status> <file>` lines, where `*` is every file.
cat > "$sandbox/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
urls=(); outs=(); write=""; early=0
while [ $# -gt 0 ]; do
    case "$1" in
        -o|--output) outs+=("$2"); shift ;;
        -w|--write-out) write="$2"; shift ;;
        --fail-early) early=1 ;;
        --retry|--retry-delay|--retry-max-time|--connect-timeout|--max-time) shift ;;
        -*) ;;
        *) urls+=("$1") ;;
    esac
    shift
done
rc=0
for i in "${!urls[@]}"; do
    url="${urls[$i]}"; name="${url##*/}"; code=200
    want="https://github.com/antimatter-studios/chore/releases/download/v$(cat "$STUB/version")/$name"
    if [ "$url" != "$want" ] || [ ! -f "$STUB/files/$name" ]; then code=404; fi
    while read -r status file; do
        if [ "$file" = '*' ] || [ "$file" = "$name" ]; then code="$status"; fi
    done < "$STUB/down"
    if [ "$code" = 200 ]; then
        rc=0
        if [ -n "${outs[$i]:-}" ]; then cp "$STUB/files/$name" "${outs[$i]}" || rc=23
        else cat "$STUB/files/$name"; fi
    else
        echo "curl: (22) The requested URL returned error: $code" >&2
        rc=22
    fi
    printf '%b' "${write//'%{http_code}'/$code}"
    if [ "$rc" != 0 ] && [ "$early" = 1 ]; then break; fi
done
exit "$rc"
STUB
chmod +x "$sandbox/bin/curl"

ruby -ryaml -rfileutils -rdigest -ropen3 - "$REPO" "$sandbox" <<'RUBY'
REPO, ROOT = ARGV
PIN = File.readlines("#{REPO}/SIBLING_PINS.txt").map(&:split).find { |f| f[0] == "chore" }[1]
$fails = 0
def check(what, good, detail = "")
  puts(good ? "ok    #{what}" : "FAIL  #{what}")
  return if good
  $fails += 1
  detail.to_s.lines.last(6).each { |l| puts "        #{l.chomp}" }
end

# The steps that install chore: from its download to the sibling clones.
def install_steps(workflow)
  YAML.safe_load(File.read("#{REPO}/.github/workflows/#{workflow}"), aliases: true)["jobs"].each_value do |job|
    steps = job["steps"] || []
    first = steps.index { |s| s["run"].to_s.include?("antimatter-studios/chore/releases/download") } or next
    last = steps.index { |s| s["name"] == "Clone sibling projects" }
    return steps[first...last] if last && last > first
  end
  nil
end

# One runner running those steps. `cache` outlives it.
class Job
  attr_reader :out, :ok, :saved
  @@n = 0
  def initialize(steps, cache, version: PIN, says: "download", down: [], listed: nil, cache_down: false)
    @steps, @cache, @cache_down = steps, cache, cache_down
    @dir = "#{ROOT}/job#{@@n += 1}"
    @work, @temp, @dest, stub = %w[work temp dest stub].map { |d| "#{@dir}/#{d}" }
    FileUtils.mkdir_p([@work, @temp, @dest, "#{stub}/files", "#{@dir}/pack"])
    FileUtils.cp_r("#{REPO}/scripts", @work)
    pins = File.read("#{REPO}/SIBLING_PINS.txt").sub(/^chore\s.*$/, "chore #{version}")
    File.write("#{@work}/SIBLING_PINS.txt", pins)
    File.write("#{@dir}/pack/chore", "#!/bin/sh\necho 'chore #{version} from the #{says}'\n")
    File.chmod(0o755, "#{@dir}/pack/chore")
    tarball = "#{stub}/files/chore-#{version}-darwin-arm64.tar.gz"
    system("tar", "-czf", tarball, "-C", "#{@dir}/pack", "chore") or abort "FAIL  tar cannot build the fixture"
    sum = listed || Digest::SHA256.file(tarball).hexdigest
    File.write("#{stub}/files/checksums.txt",
               "#{"0" * 64}  chore-#{version}-linux-arm64.tar.gz\n#{sum}  #{File.basename(tarball)}\n")
    File.write("#{stub}/version", version)
    File.write("#{stub}/down", down.map { |d| "#{d}\n" }.join)
    @env = { "PATH" => "#{ROOT}/bin:#{@dest}:#{ENV["PATH"]}", "STUB" => stub, "RUNNER_TEMP" => @temp,
             "GITHUB_WORKSPACE" => @work, "GITHUB_OUTPUT" => "#{@dir}/output",
             "GITHUB_STEP_SUMMARY" => "#{@dir}/summary", "GITHUB_PATH" => "#{@dir}/path" }
    run
  end

  def value(expr)
    code = expr.gsub(/steps\.([\w-]+)\.(outputs\.([\w-]+)|outcome)/) do
      ($3 ? @outputs.dig($1, $3) : @outcomes[$1]).to_s.inspect
    end
    code = code.gsub("runner.temp", @temp.inspect).gsub("always()", "true").gsub("success()", (!@failed).to_s)
    left = code.gsub(/"[^"]*"|'[^']*'/, "").gsub(/\b(true|false)\b/, "")
    abort "FAIL  this test cannot evaluate #{expr}" if left =~ /[a-z]/i
    eval(code)
  end

  def expand(text) = text.to_s.gsub(/\$\{\{(.*?)\}\}/m) { value($1.strip).to_s }

  def cache_step(action, with)
    return [false, {}] if @cache_down
    path = File.expand_path(with["path"].strip, @work)
    entry = [with["key"], with["path"].strip]
    case action
    when "actions/cache/restore"
      hit = @cache[entry]
      if hit && with["lookup-only"] != "true"
        FileUtils.mkdir_p(path)
        hit.each { |name, data| File.binwrite("#{path}/#{name}", data) }
      end
      [true, { "cache-hit" => hit ? "true" : "" }]
    when "actions/cache/save"
      return [false, {}] unless File.directory?(path)
      @saved << with["key"]
      @cache[entry] ||= Dir.children(path).to_h { |name| [name, File.binread("#{path}/#{name}")] }
      [true, {}]
    else
      # actions/cache itself saves when the job ends, after everything the job
      # ran could have written to the copy, and not at all when the job fails.
      abort "FAIL  this test does not know #{action}: keep the copy with actions/cache/restore and actions/cache/save"
    end
  end

  def run
    @outputs, @outcomes, @failed, @saved, @out = {}, {}, false, [], +""
    @steps.each_with_index do |step, i|
      cond = step["if"].to_s.sub(/\A\s*\$\{\{(.*)\}\}\s*\z/m, '\1')
      next if @failed && !cond.include?("always()")
      next unless cond.empty? || value(cond)
      id = step["id"] || "step#{i}"
      if step["uses"]
        good, @outputs[id] = cache_step(step["uses"][/\A[^@]+/], step["with"].transform_values { |v| expand(v) })
      else
        File.write(@env["GITHUB_OUTPUT"], "")
        env = @env.merge((step["env"] || {}).transform_values { |v| expand(v) })
        script = "#{@dir}/step#{i}.sh"
        File.write(script, expand(step["run"]).gsub("/usr/local/bin", @dest))
        text, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", script, chdir: @work)
        @out << text
        good = status.success?
        @outputs[id] = File.readlines(@env["GITHUB_OUTPUT"], chomp: true).to_h { |l| l.split("=", 2) }
      end
      @outcomes[id] = good ? "success" : "failure"
      @failed ||= !good && step["continue-on-error"] != true
    end
    @ok = !@failed
    @out << "(the steps #{@ok ? "passed" : "failed"}; installed: #{installed.inspect})\n"
  end

  def installed = File.exist?("#{@dest}/chore") ? `#{@dest}/chore`.chomp : nil
  def got?(says) = @ok && installed == "chore #{PIN} from the #{says}"
  def refused? = !@ok && installed.nil?
  def leftovers = Dir.children(@work) - %w[scripts SIBLING_PINS.txt]
end

DOWN = ["504 *"]
WRONG = "f" * 64
found = {}
%w[ci.yml release.yml].each do |wf|
  steps = found[wf] = install_steps(wf)
  check("#{wf} downloads chore before it clones the siblings", steps)
  next unless steps
  check("#{wf} runs scripts/install-chore.sh", steps.any? { |s| s["run"].to_s.include?("scripts/install-chore.sh") })

  cache = {}
  job = Job.new(steps, cache, says: "kept copy")
  check("#{wf}: a download that matches its checksum is installed", job.got?("kept copy"), job.out)
  check("#{wf}: ... and kept", cache.size == 1, job.out)
  check("#{wf}: ... leaving nothing in the workspace", job.leftovers.empty?, job.leftovers.join(" "))
  kept = cache.dup

  job = Job.new(steps, kept.dup)
  check("#{wf}: a healthy download is installed although a copy is kept", job.got?("download"), job.out)

  job = Job.new(steps, kept.dup, down: DOWN)
  check("#{wf}: with the release host answering 504, the kept copy is installed", job.got?("kept copy"), job.out)
  check("#{wf}: ... with a warning naming its version", job.out =~ /^::warning::.*\b#{Regexp.escape(PIN)}\b/, job.out)
  check("#{wf}: ... and is not saved again", job.saved.empty?, job.saved.join(" "))

  job = Job.new(steps, kept.dup, down: ["504 checksums.txt"])
  check("#{wf}: a tarball whose checksums cannot be fetched is not installed; the kept copy is", job.got?("kept copy"), job.out)

  job = Job.new(steps, {}, down: DOWN)
  check("#{wf}: with no kept copy the outage fails the job", job.refused? && job.out.include?("::error::"), job.out)

  job = Job.new(steps, kept.dup, version: "999.0.0", down: DOWN)
  check("#{wf}: a kept copy of another version is not the pinned one, and the job fails", job.refused?, job.out)

  empty = {}
  job = Job.new(steps, empty, listed: WRONG)
  check("#{wf}: a download with a wrong checksum fails the job", job.refused?, job.out)
  check("#{wf}: ... and is not kept", empty.empty?)

  job = Job.new(steps, kept.dup, listed: WRONG)
  check("#{wf}: a wrong checksum fails the job although a copy is kept", job.refused?, job.out)

  job = Job.new(steps, kept.dup, down: ["404 *"])
  check("#{wf}: a release without the file fails the job although a copy is kept", job.refused?, job.out)

  damaged = kept.transform_values { |f| f.to_h { |n, d| [n, n.end_with?(".tar.gz") ? d + "x" : d] } }
  job = Job.new(steps, damaged, down: DOWN)
  check("#{wf}: a damaged kept copy is refused, and the job fails", kept.any? && job.refused?, job.out)

  job = Job.new(steps, {}, cache_down: true)
  check("#{wf}: a cache outage does not stop a healthy download", job.got?("download"), job.out)
end
check("ci.yml and release.yml install chore by the same steps", found["ci.yml"] && found["ci.yml"] == found["release.yml"])
exit($fails.zero? ? 0 : 1)
RUBY
rc=$?

echo
if [ "$rc" -eq 0 ]; then
    echo 'chore-kept-copy: all checks passed'
else
    echo 'chore-kept-copy: failed' >&2
fi
exit "$rc"
