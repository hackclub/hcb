# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Api::InvoicePolicy do
  let(:event) { create(:event) }
  let(:manager) { create(:user).tap { create(:organizer_position, event:, user: it, role: :manager) } }

  # Authz::Api::ApplicationPolicy has no new? or edit?, and no default rules.
  it "answers only create?" do
    policy = described_class.new(event, user: manager)

    expect(policy.apply(:create?)).to be(true)
    %i[new? edit? update? destroy?].each { expect(policy).not_to respond_to(it) }
    expect(described_class.const_defined?(:Scope)).to be(false)
  end
end
