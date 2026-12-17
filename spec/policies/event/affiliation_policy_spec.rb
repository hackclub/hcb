# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Event::AffiliationPolicy, type: :policy do
  describe "create?" do
    rule_matrix :create?,
                record: ->(event) { event },
                web: %i[manager parent_manager admin],
                v4: %i[manager parent_manager]
  end

  describe "destroy?" do
    rule_matrix :destroy?,
                record: ->(event) { Event::Affiliation.new(affiliable: event) },
                web: %i[manager parent_manager admin],
                v4: %i[manager parent_manager]
  end

  describe "an application's affiliations" do
    let(:application) { create(:event_application) }

    it "are the applicant's and staff's" do
      affiliation = Event::Affiliation.new(affiliable: application)

      expect(described_class.new(application, user: application.user).apply(:create?)).to be(true)
      expect(described_class.new(affiliation, user: application.user).apply(:update?)).to be(true)
      expect(described_class.new(affiliation, user: create(:user)).apply(:update?)).to be_falsey
      expect(described_class.new(affiliation, user: create(:user, :make_auditor)).apply(:destroy?)).to be_falsey
      expect(described_class.new(affiliation, user: create(:user, :make_admin)).apply(:destroy?)).to be(true)
    end

    it "aren't a signed out visitor's, even when the application has no user" do
      expect(described_class.new(Event::Application.new, user: nil).apply(:create?)).to be_falsey
      expect(described_class.new(Event::Affiliation.new(affiliable: Event::Application.new), user: nil).apply(:update?)).to be_falsey
    end
  end

  it "answers staff before reading the record" do
    admin = create(:user, :make_admin)

    expect(described_class.new(nil, user: admin).apply(:update?)).to be(true)
    expect(described_class.new(nil, user: admin).apply(:destroy?)).to be(true)
  end
end
