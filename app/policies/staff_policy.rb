# frozen_string_literal: true

# Staff-only UI that isn't about one record, like admin links and tools:
# `allowed_to?(:read?, :staff)`. read? is auditors and admins, write? admins.
class StaffPolicy < ApplicationPolicy
  def read? = staff?(:read)
  def write? = staff?(:write)

end
