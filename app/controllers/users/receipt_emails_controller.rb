# frozen_string_literal: true

module Users
  class ReceiptEmailsController < ApplicationController
    def create
      @receipt_email = current_user.receipt_emails.build(receipt_email_params)
      authorize! @receipt_email

      saved =
        begin
          @receipt_email.save
        rescue ActiveRecord::RecordNotUnique
          if current_user.receipt_emails.exists?(email: @receipt_email.email)
            @receipt_email.errors.add(:email, "has already been added")
          else
            @receipt_email.errors.add(:base, "Couldn't save email address, please try again.")
          end
          false
        end

      if saved
        respond_with_list(success: "Verification email sent to #{@receipt_email.email}. Check its inbox to confirm.")
      else
        respond_with_list(error: @receipt_email.errors.full_messages.to_sentence, new_record: @receipt_email, flash_on_stream: false)
      end
    end

    def verify
      token = params[:token].presence
      raise ActiveRecord::RecordNotFound unless token

      @receipt_email = current_user.receipt_emails.verifiable.find_by!(verification_token: token)
      authorize! @receipt_email

      @receipt_email.verify!
      redirect_to my_inbox_path, flash: { success: "#{@receipt_email.email} is verified! Forward receipts from it to receipts@hackclub.com." }
    rescue ActiveRecord::RecordNotFound
      skip_verify_authorized!
      redirect_to my_inbox_path, flash: { error: "This verification link is invalid or has expired." }
    rescue ActiveRecord::RecordInvalid
      redirect_to my_inbox_path, flash: { error: @receipt_email.errors.full_messages.to_sentence }
    end

    def resend
      @receipt_email = current_user.receipt_emails.find(params[:id])
      authorize! @receipt_email

      if @receipt_email.resend_verification!
        respond_with_list(success: "Verification email resent to #{@receipt_email.email}.")
      else
        respond_with_list(error: @receipt_email.errors.full_messages.to_sentence.presence || "Could not resend verification email.")
      end
    end

    def destroy
      @receipt_email = current_user.receipt_emails.find(params[:id])
      authorize! @receipt_email

      email = @receipt_email.email
      @receipt_email.destroy!
      respond_with_list(success: "Removed #{email} from your receipt emails.")
    end

    private

    def receipt_email_params
      params.require(:user_receipt_email).permit(:email)
    end

    def respond_with_list(success: nil, error: nil, new_record: nil, flash_on_stream: true)
      @receipt_emails = current_user.receipt_emails.ordered
      @new_receipt_email = new_record || current_user.receipt_emails.build
      status = error ? :unprocessable_content : :ok

      respond_to do |format|
        format.turbo_stream do
          if flash_on_stream
            flash.now[:success] = success if success
            flash.now[:error] = error if error
          end
          render :update_list, status:
        end
        format.html do
          redirect_back_or_to my_inbox_path, flash: (success ? { success: } : { error: })
        end
      end
    end

  end
end
