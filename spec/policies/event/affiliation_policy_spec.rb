# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::AffiliationPolicy, type: :policy do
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

      expect(described_class.new(application.user, application).create?).to be(true)
      expect(described_class.new(application.user, affiliation).update?).to be(true)
      expect(described_class.new(create(:user), affiliation).update?).to be_falsey
      expect(described_class.new(create(:user, :make_auditor), affiliation).destroy?).to be_falsey
      expect(described_class.new(create(:user, :make_admin), affiliation).destroy?).to be(true)
    end

    it "aren't a signed out visitor's, even when the application has no user" do
      expect(described_class.new(nil, Event::Application.new).create?).to be_falsey
      expect(described_class.new(nil, Event::Affiliation.new(affiliable: Event::Application.new)).update?).to be_falsey
    end
  end

  it "answers staff before reading the record" do
    admin = create(:user, :make_admin)

    expect(described_class.new(admin, nil).update?).to be(true)
    expect(described_class.new(admin, nil).destroy?).to be(true)
  end
end
