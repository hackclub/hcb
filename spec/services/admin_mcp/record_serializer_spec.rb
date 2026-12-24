# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::RecordSerializer do
  it "enforces the restricted-field policy for every exposed record type at the serialization boundary" do
    event = create(:event)
    staff = create(:user, :make_admin)
    member = create(:organizer_position, event:, role: :member).user
    reader = create(:organizer_position, event:, role: :reader).user
    outsider = create(:user)
    contexts = [staff, member, reader, outsider].map do |user|
      connection = AdminMcp::Connection.generate_for(user:, name: "Field policy").first
      AdminMcp::Context.new(connection:)
    end

    AdminMcp::Records::TYPES.each do |type, (model, *)|
      record = model.allocate
      sensitive = AdminMcp::SensitiveFields::RULES.fetch(type, {}).keys.map(&:to_sym)
      dashboard_only = AdminMcp::SensitiveFields::DASHBOARD_ONLY.fetch(type, {}).keys.map(&:to_sym)
      staff_only = described_class::STAFF_FIELDS.fetch(type, [])
      contexts.each do |context|
        fields = (sensitive | dashboard_only | staff_only | [:id]).index_with { "value" }
        markers = described_class.enforce_field_visibility!(fields, record, context:)
        expect(fields.keys).to match_array(context.staff_read? ? staff_only | [:id] : [:id]), type
        expect(markers.keys).to match_array(context.staff_read? ? [] : staff_only.map(&:to_s)), type
      end
    end
  end

  it "distinguishes hidden associations from an absent association" do
    user = create(:user, :make_admin)
    event = create(:event)
    connection = AdminMcp::Connection.generate_for(user:, name: "Scoped policy").first
    connection.update!(scoped_records: { event_ids: [event.id] })
    context = AdminMcp::Context.new(connection:)

    expect(described_class.association_markers(context, event:, creator: user, reviewer: nil)).to eq(
      "creator" => { "_hidden" => true, "reason" => "out_of_scope" }
    )
  end
end
