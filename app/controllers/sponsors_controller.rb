# frozen_string_literal: true

class SponsorsController < ApplicationController
  include SetEvent

  before_action :set_sponsor, only: [:show, :edit, :update, :destroy]
  before_action :set_event, only: [:event_index]

  # GET /sponsors
  def index
    authorize Sponsor
    @sponsors = Sponsor.all.includes(:event).order(created_at: :desc)
  end

  def event_index
    authorize @event, :sponsors?

    relation = @event.sponsors
    relation = relation.search_name(params[:q]) if params[:q].present?
    @sponsors = relation.order(created_at: :desc).page(params[:page]).per(25)

    invoices = Invoice.where(sponsor_id: @sponsors.map(&:id))
    @invoice_counts = invoices.group(:sponsor_id).count
    # Matches the "Total invoiced" stat on the invoices page, which excludes archived and voided invoices
    @invoiced_totals = invoices.where(archived_at: nil).where.not(aasm_state: "void_v2").group(:sponsor_id).sum(:item_amount)
    @last_invoiced_at = invoices.group(:sponsor_id).maximum(:created_at)
  end

  # GET /sponsors/1
  def show
    authorize @sponsor
  end

  # GET /sponsors/1/edit
  def edit
    authorize @sponsor
  end

  # POST /sponsors
  def create
    @sponsor = Sponsor.new(sponsor_params)
    @sponsor.event_id = params[:sponsor][:event_id]
    authorize @sponsor

    if @sponsor.save
      flash[:success] = "Sponsor was successfully created."
      redirect_to @sponsor
    else
      render :new, status: :unprocessable_content
    end
  end

  # PATCH/PUT /sponsors/1
  def update
    @sponsor.attributes = sponsor_params
    authorize @sponsor

    if @sponsor.save
      flash[:success] = "Sponsor was successfully updated."
      redirect_to @sponsor
    else
      render :edit, status: :unprocessable_content
    end
  end

  # DELETE /sponsors/1
  def destroy
    authorize @sponsor

    @sponsor.destroy
    flash[:success] = "Sponsor was successfully destroyed."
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
