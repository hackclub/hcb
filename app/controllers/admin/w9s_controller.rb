# frozen_string_literal: true

module Admin
  class W9sController < Admin::BaseController
    def index
      @page = params[:page] || 1
      @per = safe_per(20)
      @q = params[:q].presence

      relation = W9.all
      relation = relation.where(entity: User.search_name(@q)) if @q

      @w9s = relation.order(signed_at: :desc).page(@page).per(@per)
    end

    def new
    end

    def create
      User.find_or_create_by(email: params[:email]).w9s.create(url: params[:url], signed_at: params[:signed_at], uploaded_by: current_user)
      redirect_to admin_w9s_path
    end

  end
end
