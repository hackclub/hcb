# frozen_string_literal: true

class CardGrantSettingPolicy < ApplicationPolicy
  def update? = manager?

end
