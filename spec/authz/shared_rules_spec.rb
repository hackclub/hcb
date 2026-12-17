# frozen_string_literal: true

require "rails_helper"

# auditor_or_reader?, admin_or_member?, admin_or_manager?, auditor?, admin?
# and superadmin? are for feature rules to alias to. Views, controllers and
# helpers ask the feature rule (`allowed_to?(:view_donor_email?, donation)`),
# so each place names what it shows and the policy decides who sees it.
RSpec.describe "Shared rules" do
  it "aren't asked for directly outside policies" do
    shared = Regexp.union(%w[auditor_or_reader? admin_or_member? admin_or_manager? auditor? admin? superadmin?].map { |rule| ":#{rule}" })
    files = Dir[Rails.root.join("app/{views,controllers,helpers,components,mailers}/**/*.{rb,erb}")]

    offenders = files.flat_map do |file|
      File.readlines(file).each_with_index.filter_map do |line, index|
        "#{Pathname(file).relative_path_from(Rails.root)}:#{index + 1}" if line.match?(shared)
      end
    end

    expect(offenders).to be_empty, "Ask a feature rule that aliases to the shared rule instead:\n#{offenders.join("\n")}"
  end
end
