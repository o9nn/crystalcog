#!/usr/bin/env bash
# Exercise the checked-in workflow commands with deterministic failing tools.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/mock-bin" "$tmp/project/spec/atomspace" "$tmp/project/spec/nlp"

cat > "$tmp/extract.cr" <<'CR'
require "yaml"

def step(document : YAML::Any, job : String, name : String) : YAML::Any
  document["jobs"][job]["steps"].as_a.find { |item| item["name"]?.try(&.as_s) == name }.not_nil!
end

root, output = ARGV
main = YAML.parse(File.read(File.join(root, ".github/workflows/crystal-build.yml")))
comprehensive = YAML.parse(File.read(File.join(root, ".github/workflows/crystal-comprehensive-ci.yml")))
matrix = YAML.parse(File.read(File.join(root, ".github/workflows/crci.yml")))

{"main" => main, "comprehensive" => comprehensive, "matrix" => matrix}.each do |name, document|
  shell = document["defaults"]["run"]["shell"].as_s
  raise "#{name} must preserve pipeline failures" unless shell.includes?("pipefail")
  File.write(File.join(output, "#{name}.shell"), shell.gsub("{0}", "").strip)
end

{"install" => "Install dependencies", "build" => "Build Crystal project", "test" => "Run tests"}.each do |name, title|
  File.write(File.join(output, "#{name}.run"), step(main, "crystal-build", title)["run"].as_s)
end
File.write(File.join(output, "unit.run"), step(comprehensive, "test-matrix", "Run unit tests")["run"].as_s)

raise "main install must be frozen" unless step(main, "crystal-build", "Install dependencies")["run"].as_s.includes?("--frozen")
raise "comprehensive install must be frozen" unless step(comprehensive, "test-matrix", "Install dependencies")["run"].as_s.includes?("--frozen")
raise "matrix install must be frozen" unless step(matrix, "test", "Install shards")["run"].as_s.includes?("install --frozen")
raise "main must build the declared target inventory" unless step(main, "crystal-build", "Build additional targets")["run"].as_s.includes?("./build_all_components.sh")
raise "comprehensive must build the declared target inventory" unless step(comprehensive, "test-matrix", "Build all components")["run"].as_s.includes?("./build_all_components.sh")
reporter = step(main, "crystal-build", "Check test results")["with"]["script"].as_s
raise "test reporter must fail the job" unless reporter.includes?("core.setFailed('Crystal tests failed')")
CR
"${CRYSTAL:-crystal}" run "$tmp/extract.cr" -- "$root" "$tmp"

cat > "$tmp/mock-bin/crystal" <<'SH'
#!/usr/bin/env bash
if [[ "${FAIL_ALL:-0}" == 1 || "$*" == *"${FAIL_COMPONENT:-__never__}"* ]]; then
    echo 'fixture command failure' >&2
    exit 23
fi
printf 'fixture command success\n'
SH
cat > "$tmp/mock-bin/shards" <<'SH'
#!/usr/bin/env bash
echo 'fixture command failure' >&2
exit 23
SH
chmod +x "$tmp/mock-bin/"*
export PATH="$tmp/mock-bin:$PATH"
cd "$tmp/project"
read -r -a main_shell < "$tmp/main.shell" || true
read -r -a comprehensive_shell < "$tmp/comprehensive.shell" || true

expect_failure() {
    local name=$1
    shift
    if "$@" > "$tmp/$name.log" 2>&1; then
        cat "$tmp/$name.log"
        echo "Workflow incorrectly accepted failing $name" >&2
        exit 1
    fi
    grep -q 'fixture command failure' "$tmp/$name.log"
}
expect_failure install "${main_shell[@]}" "$tmp/install.run"
expect_failure build env FAIL_ALL=1 "${main_shell[@]}" "$tmp/build.run"
expect_failure test env FAIL_ALL=1 "${main_shell[@]}" "$tmp/test.run"
# NLP is not in CORE_DIRS: the job must still reject its failing spec directory.
expect_failure unit env FAIL_COMPONENT=spec/nlp "${comprehensive_shell[@]}" "$tmp/unit.run"
grep -q 'FATAL: 1 spec directories failed' "$tmp/unit.log"
"${comprehensive_shell[@]}" "$tmp/unit.run" > "$tmp/unit-success.log" 2>&1
grep -q '2 passed, 0 failed' "$tmp/unit-success.log"
printf 'Crystal CI contract regressions passed (pipeline failures, lockfile and non-core specs).\n'
