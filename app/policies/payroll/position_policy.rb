# frozen_string_literal: true

# Callers ask new?, create? and review? about the org, and the rest about a
# position.
class Payroll::PositionPolicy < ApplicationPolicy
  # The contractor's details (rate, email, invoices, payments) are sensitive.
  def show? = org_allows?(:contractor_details?)

  # Inviting a contractor starts a transfer on an org with contractors.
  def new? = org_allows?(:contractors?) && org_allows?(:new_transfer?) && !org.financially_frozen?
  def create? = org_allows?(:contractors?) && org_allows?(:create_transfer?) && !org.financially_frozen?
  alias_rule :contract?, :review?, to: :create?

  # Locked once its contract is fully signed, so the terms match what was
  # signed. Unlike ContractPolicy, anyone who can edit the position can void
  # its own pending contract.
  def update? = create? && !contract_fully_signed?
  alias_rule :void_pending_contract?, to: :update?

  # Renewing reissues the contract for a new term, so it requires the same
  # permission as creating a contractor.
  def renew? = create? && record.renewable?
  alias_rule :create_renewal?, to: :renew?

  def terminate? = org_allows?(:contractors?) && org_allows?(:create_transfer?)

  # Staff open the signed contract's document page; everyone else downloads it.
  alias_rule :view_contract_document?, to: :auditor?

  def onboarding?
    return false if user.nil?
    return true if staff?(:read)
    return true if record.payee.legal_entity&.users&.include?(user)

    user.email == record.payee.email
  end

  private

  def org = record.is_a?(::Payroll::Position) ? record.event : record

  # `with:` since callers may pass the org itself, which `allowed_to?` would
  # otherwise ask of this policy.
  def org_allows?(rule) = allowed_to?(rule, org, with: EventPolicy)

  def contract_fully_signed?
    record.is_a?(::Payroll::Position) && record.contracts.not_voided.where(aasm_state: :signed).exists?
  end

end
