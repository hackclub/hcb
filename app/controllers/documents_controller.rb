# frozen_string_literal: true

class DocumentsController < ApplicationController
  include SetEvent

  before_action :set_event, only: [:index, :new, :fiscal_sponsorship_letter, :verification_letter, :ways_to_give], if: -> { params[:id] || params[:event_id] }
  before_action :set_document, except: [:common_index, :index, :new, :create, :fiscal_sponsorship_letter, :verification_letter, :ways_to_give]
  skip_verify_authorized only: [:index]

  def common_index
    authorize! @active_documents = Document.common.active
    authorize! @archived_documents = Document.common.archived

    # With the admin redesign, this renders inside the admin shell (it's in the
    # admin nav, and only auditors can see it).
    render_in_admin_shell if Admin::SidebarLayout.enabled_for?(current_user)
  end

  def index
    @active_documents = @event.documents.with_attached_file.includes(:user).active.order(created_at: :desc)
    @active_common_documents = Document.common.with_attached_file.active.order(created_at: :desc)
    @archived_documents = @event.documents.with_attached_file.includes(:user).archived.order(created_at: :desc)
    @archived_common_documents = Document.common.with_attached_file.archived.order(created_at: :desc)

    authorize! @event, with: DocumentPolicy
  end

  def new
    # documents whose event_id is nil is shared across
    # all events
    @document = Document.new(event: @event.presence)
    authorize! @document

    # Also loaded into the modal on the common documents list, which takes the form's frame from the page
    render_in_admin_shell if admin_shell?(@document)
  end

  def create
    @document = Document.new(document_params)
    @document.user = current_user
    authorize! @document

    if @document.save
      flash[:success] = "Document successfully added"
      redirect_to @document
    else
      if admin_shell?(@document)
        render_in_admin_shell :new, status: :unprocessable_content
      else
        render :new, status: :unprocessable_content
      end
    end
  end

  def show
    # For common documents (event_id: nil), redirect non-admin users to the download URL
    if @document.common? && !allowed_to?(:open_common_document_page?, @document)
      authorize! @document, to: :download?
      redirect_to document_download_path(@document)
      return
    end

    authorize! @document

    return unless admin_shell?(@document)

    # With the admin redesign, the common documents grid opens a document in a popover.
    if params[:frame].present? && turbo_frame_request?
      render :frame, layout: false
    else
      render_in_admin_shell
    end
  end

  def edit
    authorize! @document

    render_in_admin_shell if admin_shell?(@document)
  end

  def update
    @document.assign_attributes(document_params)
    authorize! @document

    if @document.save
      flash[:success] = "Document successfully updated"
      redirect_to @document
    elsif admin_shell?(@document)
      render_in_admin_shell :edit, status: :unprocessable_content
    else
      render :edit, status: :unprocessable_content
    end
  end

  def toggle_archive
    authorize! @document

    if @document.active?
      @document.mark_archive!(current_user)
      flash[:success] = "Document successfully archived."
    else
      @document.mark_unarchive!
      flash[:success] = "Document successfully unarchived."
    end

    redirect_to @document
  end

  def destroy
    authorize! @document

    @document.destroy!

    flash[:success] = "Document successfully deleted."
    redirect_to @document.event || documents_path
  end

  def download
    authorize! @document

    redirect_to url_for(@document.file)

    DocumentDownload.from_request(
      request,
      document: @document,
      user: current_user
    ).save!
  end

  def fiscal_sponsorship_letter
    authorize! @event, with: DocumentPolicy

    respond_to do |format|
      format.pdf do
        render_pdf "fiscal_sponsorship_letter", fit_to_one_page: true
      end

      format.png do
        expires_in 1.hour
        send_data ::DocumentPreviewService.new(type: :fiscal_sponsorship_letter, event: @event).run, filename: "fiscal_sponsorship_letter.png"
      end
    end
  end

  def verification_letter
    authorize! @event, with: DocumentPolicy

    @contract_signers = @event.organizer_positions.where(is_signee: true).includes(:user).map(&:user)

    respond_to do |format|
      format.pdf do
        render_pdf "Verification Letter for #{ActiveStorage::Filename.new(@event.name).sanitized}", template: "documents/verification_letter", fit_to_one_page: true
      end

      format.png do
        expires_in 1.hour
        send_data ::DocumentPreviewService.new(type: :verification_letter, event: @event, contract_signers: @contract_signers).run, filename: "verification_letter.png"
      end
    end
  end

  def ways_to_give
    authorize! @event, with: DocumentPolicy

    @show_bank_details = allowed_to?(:ways_to_give_bank_details?, @event, with: DocumentPolicy)

    response.headers["Cache-Control"] = "no-store"

    respond_to do |format|
      format.pdf do
        filename = "Ways to Give to #{ActiveStorage::Filename.new(@event.name).sanitized}"
        filename = "CONFIDENTIAL #{filename}" if @show_bank_details
        render_pdf filename, template: "documents/ways_to_give", fit_to_one_page: true
      end

      # The thumbnail on the Documents tab never shows bank details.
      format.png do
        send_data ::DocumentPreviewService.new(type: :ways_to_give, event: @event, show_bank_details: false).run, filename: "ways_to_give.png"
      end
    end
  end

  private

  # Shared documents (no organization) are managed from the admin nav, so with
  # the admin redesign they render inside the admin shell.
  def admin_shell?(document)
    document.event_id.nil? && Admin::SidebarLayout.enabled_for?(current_user)
  end

  def render_in_admin_shell(action = nil, **options)
    request.variant = :sidebar
    render action, layout: "admin", **options
  end

  def document_params
    params.require(:document).permit(:event_id, :name, :file, :category)
  end

  def set_document
    @page = params[:page] || 1
    @per = safe_per(20)

    @document = Document.friendly.find(params[:id] || params[:document_id])
    @downloads = @document.downloads.page(@page).per(@per)
    @event = @document.event
  end

end
