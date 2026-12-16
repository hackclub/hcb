# frozen_string_literal: true

module Admin
  class CheckDepositsController < ApplicationController
    skip_after_action :verify_authorized # do not force pundit
    before_action :signed_in_admin

    include Admin::SidebarLayout

    def index
      @page = params[:page] || 1
      @per = safe_per(20)
      @check_deposits = CheckDeposit.page(@page).per(@per).order(Arel.sql("column_id IS NULL AND increase_id IS NULL DESC, created_at DESC"))
    end

    def show
      @check_deposit = CheckDeposit.find(params[:id])

      unless @check_deposit.manual_submission_required?
        redirect_to ledger_item_path(@check_deposit.ledger_item)
      end
    end

    def submit
      @check_deposit = CheckDeposit.find(params[:id])

      if params[:column_id].blank?
        # This guard clause is necessary because `ColumnService.get` won't
        # error, but rather return a string (301 status code), when given an
        # empty string.
        flash.now[:error] = "Column ID is required."
        return render :show, status: :unprocessable_content
      end
      unless params[:column_id].match?(/\A[a-z]+_[A-Za-z0-9]+\z/)
        flash.now[:error] = "Column ID is not valid."
        return render :show, status: :unprocessable_content
      end
      ColumnService.get "/transfers/checks/#{params[:column_id]}"

      @check_deposit.update!(column_id: params[:column_id], status: :submitted)
      redirect_to admin_check_deposits_path, flash: { success: "Check deposit processed!" }
    rescue ActiveRecord::RecordInvalid
      flash.now[:error] = "Another check deposit has already been processed with this ID."
      render :show, status: :unprocessable_content
    rescue Faraday::Error => e
      Rails.error.report(e)
      flash.now[:error] = "Something went wrong: #{ColumnService.error_to_admin_message(e)}"
      render :show, status: :unprocessable_content
    rescue => e
      Rails.error.report(e)
      flash.now[:error] = "Something went wrong :("
      render :show, status: :unprocessable_content
    end

    def reject
      @check_deposit = CheckDeposit.find(params[:id])
      @check_deposit.update!(status: :rejected, rejection_reason: params[:reason])
      redirect_to admin_check_deposits_path, flash: { success: "Check rejected :(" }
    end

  end
end
