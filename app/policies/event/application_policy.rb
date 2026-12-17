# frozen_string_literal: true

class Event::ApplicationPolicy < ApplicationPolicy
  def create? = applicant?

  def show? = applicant? || staff?(:read)
  alias_rule :personal_info?, :project_info?, :videos?, :agreement?, :sign_agreement?, :review?, to: :show?

  def submission? = (applicant? && !record.draft?) || staff?(:read)
  # Opening the application's steps once it's submitted or archived, which
  # sends the applicant back to the application instead.
  alias_rule :open_steps_in_any_state?, to: :auditor?
  def airtable? = staff?(:read)

  def edit? = staff?(:write)
  alias_rule :admin_approve?, :admin_reject?, :admin_activate?, to: :edit?

  def update?
    return true if staff?(:write)
    return applicant? if record.draft?

    false
  end
  alias_rule :submit?, to: :update?

  def archive? = staff?(:write) || applicant?
  alias_rule :unarchive?, :mark_videos_watched?, to: :archive?

  def resend_to_cosigner?
    return false if record.contract&.party(:cosigner).nil?

    record.contract.party(:cosigner).pending? && (applicant? || staff?(:write))
  end

  private

  def applicant? = user.present? && record.user == user

end
