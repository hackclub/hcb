# frozen_string_literal: true

require "rails_helper"

# Event is soft-deleted (acts_as_paranoid), so a payee, payment, contractor
# position or employee can outlive its org and answer `record.event` with nil.
# The per-policy equivalence specs only build records on live orgs; this asks
# both versions about records whose org is gone.
RSpec.describe "Authz equivalence on a deleted org", type: :policy do
  before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

  # [persona, surface, rule, pundit, authz] wherever the facade answers
  # differently, on the web and with each kind of v4 token. As in
  # authz_equivalence, Pundit raising where Authz denies is the same answer.
  # Raising on both sides only is for the rules named in `raises:`.
  def differences(facade, rules: nil, raises: [])
    legacy = AuthzEquivalence.legacy_for(facade)

    AuthorizationMatrix::PERSONAS.flat_map do |persona|
      event = authz_org.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) }
      user = authz_user(persona, event)
      record = yield(event, user)
      event.update_column(:deleted_at, Time.current)
      record = record.class.find(record.id) if record.persisted?
      record.association(:employee).reset if record.is_a?(Employee::Payment)
      expect(record.try(:event) || record.try(:employee)&.event).to be_nil

      AuthzEquivalence::SURFACES.keys.flat_map do |surface|
        context = authz_equivalence_context(user, surface)
        (rules || AuthzEquivalence.rules(legacy)).filter_map do |rule|
          pundit = AuthzEquivalence.outcome { legacy.new(context, record).public_send(rule) }
          authz = AuthzEquivalence.outcome { facade.new(context, record).public_send(rule) }
          next if AuthzEquivalence.same?(pundit, authz, raise_expected: raises.include?(rule))

          [persona, surface, rule, pundit, authz]
        end
      end
    end
  end

  it "Payroll::PositionPolicy answers like Pundit" do
    expect(differences(Payroll::PositionPolicy) { |event| create(:payroll_position, payee: create(:payee, event:)) }).to be_empty
  end

  it "Payroll::InvoicePolicy answers like Pundit" do
    found = differences(Payroll::InvoicePolicy) do |event|
      create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded).invoices.create!(
        name: "Hours", amount_cents: 50_00, currency: "USD", start_date: Date.current, end_date: Date.current + 6.days
      )
    end
    expect(found).to be_empty
  end

  # Without an org there are no members to look up, so only staff get an answer.
  it "PaymentPolicy#show? answers like Pundit" do
    expect(differences(PaymentPolicy, rules: %i[show?], raises: %i[show?]) { |event| create(:payment, payee: create(:payee, event:)) }).to be_empty
  end

  it "PaymentPolicy#cancel? and #retry? answer like Pundit" do
    expect(differences(PaymentPolicy, rules: %i[cancel? retry?]) { |event| create(:payment, payee: create(:payee, event:)) }).to be_empty
  end

  it "PayeePolicy#choose_legal_entity? and #set_legal_entity? answer like Pundit" do
    found = differences(PayeePolicy, rules: %i[choose_legal_entity? set_legal_entity?]) { |event| create(:payee, event:, legal_entity: nil) }
    expect(found).to be_empty
  end

  it "PayeePolicy#new? and #create? answer like Pundit" do
    expect(differences(PayeePolicy, rules: %i[new? create?]) { |event| create(:payee, event:) }).to be_empty
  end

  it "PayeePolicy#edit?, #update? and #archive? answer like Pundit" do
    expect(differences(PayeePolicy, rules: %i[edit? update? archive?]) { |event| create(:payee, event:) }).to be_empty
  end

  it "EmployeePolicy#show? and #onboard? answer like Pundit" do
    expect(differences(EmployeePolicy, rules: %i[show? onboard?]) { |event| Employee.create!(event:, entity: create(:user)) }).to be_empty
  end

  it "EmployeePolicy#new?, #terminate? and #destroy? answer like Pundit" do
    expect(differences(EmployeePolicy, rules: %i[new? terminate? destroy?]) { |event| Employee.create!(event:, entity: create(:user)) }).to be_empty
  end

  it "Employee::PaymentPolicy#stub? answers like Pundit" do
    found = differences(Employee::PaymentPolicy, rules: %i[stub?]) do |event|
      Employee::Payment.new(employee: Employee.create!(event:, entity: create(:user)))
    end
    expect(found).to be_empty
  end

  it "Employee::PaymentPolicy#new?, #create? and #review? answer like Pundit" do
    found = differences(Employee::PaymentPolicy, rules: %i[new? create? review?]) do |event|
      Employee::Payment.new(employee: Employee.create!(event:, entity: create(:user)))
    end
    expect(found).to be_empty
  end
end
