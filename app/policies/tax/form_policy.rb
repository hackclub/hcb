# frozen_string_literal: true

# Callers ask create? about the legal entity, import_from_tax1099? and
# import_from_taxbandits? about the class, and the rest about a form.
class Tax::FormPolicy < ApplicationPolicy
  def show? = staff?(:read) || in_entity?(record.legal_entity)
  alias_rule :electronic_consent?, to: :show?

  def create? = staff?(:write) || in_entity?(record)
  def completed? = staff?(:write) || in_entity?(record.legal_entity)

  def update_electronic_consent? = in_entity?(record.legal_entity)
  alias_rule :create_legal_entity?, :switch_legal_entity?, :discard?, :download?, to: :update_electronic_consent?

  # A person's own information, so its own rule.
  # Importing W-9s and W-8s collected through Tax1099.
  def import_from_tax1099? = staff?(:write)

  # Importing W-9s and W-8s sent from TaxBandits directly, not by HCB.
  def import_from_taxbandits? = staff?(:write)

  private

  def in_entity?(legal_entity) = user.present? && legal_entity.emails.include?(user.email)

end
