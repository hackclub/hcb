# frozen_string_literal: true

module Admin
  class BaseController < ApplicationController
    skip_verify_authorized
    before_action :signed_in_admin

    include Admin::SidebarLayout

    include SetGovernanceRequestContext
    include Admin::TransferApprovable

  end
end
