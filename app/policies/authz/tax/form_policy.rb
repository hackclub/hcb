# frozen_string_literal: true

# Callers ask create? about the legal entity, and the rest about a form.
class Authz::Tax::FormPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || in_entity?(record.legal_entity)
  alias_rule :electronic_consent?, to: :show?

  def create? = staff?(:write) || in_entity?(record)
  def completed? = staff?(:write) || in_entity?(record.legal_entity)

  def update_electronic_consent? = in_entity?(record.legal_entity)
  alias_rule :create_legal_entity?, :switch_legal_entity?, :discard?, :download?, to: :update_electronic_consent?

  private

  def in_entity?(legal_entity) = user.present? && legal_entity.emails.include?(user.email)

end
