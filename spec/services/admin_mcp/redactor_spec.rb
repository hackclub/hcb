# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::Redactor do
  let(:user) { build_stubbed(:user) }

  it "classifies credentials and sensitive field variants" do
    expect(described_class.credential_field?(:clientSecret)).to be true
    expect(described_class.credential_field?(:summary)).to be false
    expect(described_class.sensitive_field?(:birthday_ciphertext)).to be true
    expect(described_class.sensitive_field?(:stripe_shipping_address_line1)).to be true
    expect(described_class.sensitive_field?(:summary)).to be false
  end

  it "omits credentials even for an authorized viewer and leaves missing values nil" do
    expect(described_class.redact_sensitive(record: user, field: :api_key, value: nil, user_can_see: true)).to eq(:omit)
    expect(described_class.redact_sensitive(record: user, field: :birthday, value: nil, user_can_see: true)).to be_nil
  end

  it "shows an approval hint only when the viewer is authorized to see the field" do
    birthday = Date.new(2000, 1, 1)
    expect(described_class.redact_sensitive(record: user, field: :birthday, value: birthday, user_can_see: true)).to eq(
      "_hidden" => true, "reason" => "sensitive_data_requires_approval", "field" => "birthday", "record_type" => "User",
      "record_id" => user.id, "request_tool" => "request_sensitive_data_access"
    )
    expect(described_class.redact_sensitive(record: user, field: :birthday, value: birthday, user_can_see: false)).to eq(
      "_hidden" => true, "reason" => "not_authorized"
    )
  end

  it "redacts nested credential keys without changing the input, including within arrays" do
    arguments = { query: "safe", filters: [{ "apiKey" => "fake value" }, nil], intent: "Do not log hcb_amcp_#{"a" * 64}" }

    expect(described_class.redact_arguments(arguments)).to eq(query: "safe", filters: [{ "apiKey" => "[REDACTED]" }, nil], intent: "Do not log [REDACTED]")
    expect(arguments[:filters].first["apiKey"]).to eq("fake value")
  end
end
