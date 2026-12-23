# frozen_string_literal: true

class GSuiteAccountsController < ApplicationController
  include SetEvent
  include Admin::SidebarShell

  admin_sidebar_shell only: :index

  before_action :set_g_suite_account, only: [:edit, :update, :reset_password, :toggle_suspension, :unmanage]
  before_action :set_event_g_suite, only: [:bulk_upload_form, :bulk_upload, :bulk_upload_template]

  def index
    authorize! GSuiteAccount

    @under_review = GSuiteAccount.under_review.order(created_at: :desc)
    @g_suite_accounts = GSuiteAccount.all.order(created_at: :desc).page params[:page]
  end

  def create
    @g_suite = GSuite.find(params[:g_suite_id])
    @event = @g_suite.event

    authorize! @g_suite, with: GSuiteAccountPolicy

    begin
      GSuiteAccountService::Create.new(
        g_suite: @g_suite,
        current_user:,
        backup_email: g_suite_account_params[:backup_email],
        address: g_suite_account_params[:address],
        first_name: g_suite_account_params[:first_name],
        last_name: g_suite_account_params[:last_name]
      ).run

      flash[:success] = "Google Workspace account created."
    rescue ActiveRecord::RecordInvalid => e
      flash[:error] = e.message
    rescue => e
      Rails.error.report(e)

      flash[:error] = e.message
    end

    redirect_to event_g_suite_overview_path(event_id: @event.slug)
  end

  def edit
    authorize! @g_suite_account
    @event = @g_suite_account.g_suite.event
  end

  def update
    authorize! @g_suite_account

    if @g_suite_account.update(g_suite_account_params)
      if @g_suite_account.previous_changes[:initial_password]
        @g_suite_account.update(accepted_at: Time.now)
        flash[:info] = "Accepted!"
      end
      flash[:success] = "Saved changes to Google Workspace account."
      redirect_to g_suite_accounts_path
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    @g_suite_account = GSuiteAccount.find(params[:id])
    @event = @g_suite_account.g_suite.event

    authorize! @g_suite_account

    if @g_suite_account.destroy
      # The account row is gone, so the activity hangs off the domain.
      @g_suite_account.g_suite.record_activity("account_deleted", owner: current_user, address: @g_suite_account.address)
      flash[:success] = "Google Workspace account deleted successfully."
    else
      flash[:error] = "Error while trying to delete Google Workspace account. Please check Google Workspace dashboard for more information."
    end

    redirect_to event_g_suite_overview_path(event_id: @event.slug)
  end

  def reset_password
    authorize! @g_suite_account

    @event = @g_suite_account.g_suite.event

    if @g_suite_account.reset_password!
      flash[:success] = "We just sent reset instructions to the backup email for #{@g_suite_account.address}."
      redirect_to event_g_suite_overview_path(event_id: @event.slug)
    else
      flash[:error] = "Something went wrong while trying to reset the password for #{@g_suite_account.address}."
      redirect_to event_g_suite_overview_path(event_id: @event.slug)
    end
  end

  def toggle_suspension
    authorize! @g_suite_account

    @event = @g_suite_account.g_suite.event

    if @g_suite_account.toggle_suspension!
      @g_suite_account.g_suite.record_activity(@g_suite_account.suspended? ? "account_suspended" : "account_unsuspended", owner: current_user, address: @g_suite_account.address)
      flash[:success] = "#{@g_suite_account.address} has been successfully #{@g_suite_account.suspended? ? 'suspended' : 're-activated'}."
      redirect_to event_g_suite_overview_path(event_id: @event.slug)
    else
      flash[:error] = "Something went wrong while trying to #{@g_suite_account.suspended? ? 'suspended' : 're-activate'} #{@g_suite_account.address}."
      redirect_to event_g_suite_overview_path(event_id: @event.slug)
    end
  end

  # Removes the account from HCB management, leaving the Google Workspace user
  # (and its aliases) intact. See `GSuiteAccount#unmanage!`.
  def unmanage
    authorize! @g_suite_account

    @event = @g_suite_account.g_suite.event
    address = @g_suite_account.address

    begin
      @g_suite_account.unmanage!(confirm: params[:confirm])

      flash[:success] = "#{address} is no longer managed by HCB. The Google Workspace account still exists."
    rescue => e
      Rails.error.report(e)

      flash[:error] = "Something went wrong while trying to unmanage #{address}."
    end

    redirect_to event_g_suite_overview_path(event_id: @event.slug)
  end

  def bulk_upload_form
    authorize! @g_suite, to: :bulk_upload_accounts?
  end

  def bulk_upload
    authorize! @g_suite, to: :bulk_upload_accounts?

    unless params[:csv_file].respond_to?(:read)
      flash.now[:error] = "Please select a CSV file to upload"
      render :bulk_upload_form, status: :unprocessable_content
      return
    end

    result = GSuiteAccountService::BulkCreate.new(
      g_suite: @g_suite,
      csv_file: params[:csv_file],
      current_user:
    ).run

    if result.success?
      messages = []
      if result.queued_count.positive?
        messages << "Creating #{helpers.pluralize(result.queued_count, "Google Workspace account")}. We'll email you the results when it's done."
      end
      if result.skipped_addresses.any?
        messages << "Skipped #{result.skipped_addresses.size} that already #{result.skipped_addresses.one? ? "exists" : "exist"}: #{result.skipped_addresses.to_sentence}."
      end
      flash[:success] = messages.join(" ")
      redirect_to event_g_suite_overview_path(event_id: @event.slug)
    else
      flash.now[:error] = result.errors.join(". ")
      render :bulk_upload_form, status: :unprocessable_content
    end
  end

  def bulk_upload_template
    authorize! @g_suite, to: :bulk_upload_accounts?

    csv_content = CSV.generate do |csv|
      csv << GSuiteAccountService::BulkCreate::REQUIRED_HEADERS
      csv << ["Jane", "Doe", "jane", "jane.doe@example.com"]
    end

    send_data csv_content,
              filename: "google_workspace_accounts_template.csv",
              type: "text/csv",
              disposition: "attachment"
  end

  private

  def set_event_g_suite
    set_event
    return if performed?

    @g_suite = @event.g_suites.first
    raise ActiveRecord::RecordNotFound if @g_suite.nil?
  end

  def set_g_suite_account
    @g_suite_account = GSuiteAccount.find(params[:g_suite_account_id] || params[:id])
  end

  def g_suite_account_params
    params.require(:g_suite_account).permit(:backup_email, :address, :accepted_at, :initial_password, :g_suite_id, :first_name, :last_name)
  end

end
