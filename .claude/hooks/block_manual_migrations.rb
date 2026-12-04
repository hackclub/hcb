# frozen_string_literal: true

# PreToolUse hook for Write and Bash: block creating new migration files by hand.
# Editing a migration that already exists (e.g. one a generator just created) is
# allowed.
#
# Write is the obvious route, but Claude Code often writes files from Bash
# instead (`cat > db/migrate/... <<EOF`, `tee`, `printf >`, `cp`, `mv`), so this
# hook also inspects Bash commands for migration paths that don't exist yet.
#
# Claude Code sends the tool call as JSON on stdin. Run with `ruby --disable-gems`
# so it starts in a few milliseconds.
require "json"

begin
  input = JSON.parse($stdin.read)
rescue JSON::ParserError => e
  warn "block-manual-migrations hook could not parse the tool input: #{e.message}"
  exit 2
end

# Relative paths in a Bash command are relative to the session's working
# directory, which is the worktree when Claude is working inside one.
base = input["cwd"].to_s.empty? ? File.expand_path(ENV.fetch("CLAUDE_PROJECT_DIR", Dir.pwd)) : input["cwd"]

MIGRATION_FILE = /(?:\A|\/)db\/migrate\/\d+_[A-Za-z0-9_]+\.rb\z/

candidates =
  case input["tool_name"]
  when "Write"
    [input.dig("tool_input", "file_path")]
  when "Bash"
    command = input.dig("tool_input", "command").to_s
    # Any token that names a migration file. Quotes are stripped so
    # `"db/migrate/x.rb"` and `'db/migrate/x.rb'` are seen as well.
    command.scan(/[\w.\/~-]*db\/migrate\/\d+_[A-Za-z0-9_]+\.rb/).map { |token| token.delete("\"'") }
  else
    []
  end

# Normalize so `.`, `..`, doubled slashes, and relative paths can't slip past.
missing = candidates.compact.reject(&:empty?)
                    .map { |candidate| File.expand_path(candidate, base) }
                    .select { |path| path.match?(MIGRATION_FILE) && !File.exist?(path) }

exit 0 if missing.empty?

warn "Don't hand-write migration files (#{missing.map { |path| File.basename(path) }.join(", ")}). Generate it with a Rails generator (e.g. `bin/rails generate migration AddFooToBars foo:string` or `bin/rails generate model ...`) so it gets a correct timestamp, then edit the generated file. Don't rename a generated migration to pick a different timestamp either. See https://guides.rubyonrails.org/active_record_migrations.html#generating-migration-files for more information."
exit 2
