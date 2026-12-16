# frozen_string_literal: true

class SponsorsController < ApplicationController
  include SetEvent
  include Admin::SidebarShell

  admin_sidebar_shell only: :index

  before_action :set_sponsor, only: [:show, :edit, :update, :destroy]
  before_action :set_event, only: [:event_index]

  # GET /contacts
  def index
    authorize! Sponsor
    @sponsors = Sponsor.all.includes(:event).order(created_at: :desc)
  end

  def event_index
    authorize! @event, to: :sponsors?

    relation = @event.sponsors
    relation = relation.search_name(params[:q]) if params[:q].present?
    @sponsors = relation.order(created_at: :desc).page(params[:page]).per(25)

    invoices = Invoice.where(sponsor_id: @sponsors.map(&:id))
    @invoice_counts = invoices.group(:sponsor_id).count
    # Same formula as the "Total invoiced" stat in InvoicesController#index:
    # voided invoices and archived unpaid invoices don't count, archived paid ones do.
    totals = invoices.group(:sponsor_id).sum(:item_amount)
    archived_unpaid = invoices.unpaid.archived.group(:sponsor_id).sum(:item_amount)
    voided = invoices.void_v2.group(:sponsor_id).sum(:item_amount)
    @invoiced_totals = totals.to_h { |sponsor_id, total| [sponsor_id, total - archived_unpaid.fetch(sponsor_id, 0) - voided.fetch(sponsor_id, 0)] }
    @last_invoiced_at = invoices.group(:sponsor_id).maximum(:created_at)
  end

  # GET /contacts/new
  def new
    @sponsor = Sponsor.new(event_id: params[:event_id])
    authorize! @sponsor
  end

  # GET /contacts/1
  def show
    authorize! @sponsor
  end

  # GET /contacts/1/edit
  def edit
    authorize! @sponsor
  end

  # POST /contacts
  def create
    @sponsor = Sponsor.new(sponsor_params)
    @sponsor.event_id = params[:sponsor][:event_id]
    authorize! @sponsor

    if @sponsor.save
      flash[:success] = "Contact was successfully created."
      redirect_to @sponsor
    else
      render :new, status: :unprocessable_content
    end
  end

  # PATCH/PUT /contacts/1
  def update
    @sponsor.attributes = sponsor_params
    authorize! @sponsor

    if @sponsor.save
      flash[:success] = "Contact was successfully updated."
      redirect_to @sponsor
    else
      render :edit, status: :unprocessable_content
    end
  end

  # DELETE /contacts/1
  def destroy
    authorize! @sponsor

    @sponsor.destroy
    flash[:success] = "Contact was successfully deleted."
    redirect_to sponsors_path
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_sponsor
    @sponsor = Sponsor.friendly.find(params[:id])
    @event = @sponsor.event
  end

  # Only allow a trusted parameter "white list" through.
  def sponsor_params
    # see pundit readme for details on permitted_attributes
    params.require(:sponsor).permit(policy(Sponsor).permitted_attributes)
  end

end
