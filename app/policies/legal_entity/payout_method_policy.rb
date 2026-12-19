# frozen_string_literal: true

class LegalEntity::PayoutMethodPolicy < ApplicationPolicy
  def create? = owns_legal_entity? || staff?(:write)
  def update? = owns_legal_entity? || staff?(:write)
  alias_rule :set_default?, :archive?, :complete_details?, to: :update?

  private

  def owns_legal_entity? = user.present? && user.legal_entities.include?(record.legal_entity)

end
