# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::Hcb::TotalUsers do
  subject(:counted) { described_class.counted_users }

  let_it_be(:user) { create(:user) }

  it "doesn't count someone who only signed up" do
    user

    expect(counted).not_to include(user)
  end

  it "counts organization team members" do
    create(:organizer_position, user:)

    expect(counted).to include(user)
  end

  it "counts card grant recipients" do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    grant = create(:card_grant)

    expect(counted).to include(grant.user)
  end

  it "counts people who filed a reimbursement report" do
    create(:reimbursement_report, user:)

    expect(counted).to include(user)
  end

  it "counts legacy employees" do
    Employee.create!(entity: user, event: create(:event))

    expect(counted).to include(user)
  end

  it "counts people who submitted an application, but not drafts" do
    submitted = create(:event_application, user:).tap { |a| a.update_columns(submitted_at: Time.current) }
    drafter = create(:event_application).user

    expect(counted).to include(submitted.user)
    expect(counted).not_to include(drafter)
  end

  describe "contractors" do
    let_it_be(:legal_entity) { create(:legal_entity_user, user:).legal_entity }

    def position(aasm_state)
      create(:payroll_position, payee: create(:payee, legal_entity:)).tap { |p| p.update_columns(aasm_state:) }
    end

    it "counts people hired as contractors" do
      position("onboarded")

      expect(counted).to include(user)
    end

    it "counts people whose contract has ended" do
      position("terminated")

      expect(counted).to include(user)
    end

    it "doesn't count positions that were never offered or were turned down" do
      position("draft")
      position("rejected")

      expect(counted).not_to include(user)
    end
  end

  it "counts each person once" do
    create(:organizer_position, user:)
    create(:event_application, user:).update_columns(submitted_at: Time.current)

    expect(described_class.new.calculate).to eq(1)
  end
end

RSpec.describe Metric::Hcb::NewUsers do
  it "counts the same people as TotalUsers, if their account is from this year" do
    this_year = create(:user)
    create(:organizer_position, user: this_year)
    this_year.update_columns(created_at: Time.utc(Metric.year, 3, 1))

    last_year = create(:user)
    create(:organizer_position, user: last_year)
    last_year.update_columns(created_at: Time.utc(Metric.year - 1, 3, 1))

    create(:user).update_columns(created_at: Time.utc(Metric.year, 3, 1)) # only signed up

    expect(described_class.new.calculate).to eq(1)
  end
end
