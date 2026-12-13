# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::ScrubPapertrailTaxFormSigningUrlTask do
  def create_version(item_type: "Tax::Form", object: nil, object_changes: nil)
    PaperTrail::Version.create!(item_type:, item_id: 1, event: "update", object:, object_changes:)
  end

  it "only collects Tax::Form versions that contain a signing URL" do
    in_object = create_version(object: { "id" => 1, "signing_url" => "https://example.com/?whid=1" })
    in_changes = create_version(object_changes: { "signing_url" => [nil, "https://example.com/?whid=1"] })
    clean = create_version(object: { "id" => 1 }, object_changes: { "aasm_state" => ["pending", "sent"] })
    other_model = create_version(item_type: "User", object: { "signing_url" => "https://example.com" })

    expect(described_class.collection).to contain_exactly(in_object, in_changes)
    expect(described_class.collection).not_to include(clean, other_model)
  end

  it "removes the signing URL from object and object_changes and keeps everything else" do
    version = create_version(
      object: { "id" => 1, "aasm_state" => "pending", "signing_url" => "https://example.com/?whid=1" },
      object_changes: {
        "aasm_state"           => ["pending", "sent"],
        "signing_url"          => [nil, "https://example.com/?whid=1"],
        "migrated_signing_url" => [nil, true]
      }
    )

    described_class.process(version)
    version.reload

    expect(version.object).to eq({ "id" => 1, "aasm_state" => "pending" })
    expect(version.object_changes).to eq({ "aasm_state" => ["pending", "sent"] })
  end
end
