# frozen_string_literal: true

module UserService
  class ExchangeLoginCodeForUser
    def initialize(user_id:, login_code:, sms: false)
      @user_id = user_id
      @login_code = login_code
      @sms = sms
    end

    def run
      if @sms
        exchange_login_code_by_sms
      else
        exchange_login_code_by_email
      end
    end

    private

    def exchange_login_code_by_sms
      login_code = @login_code.delete("-")
      user = User.find(@user_id)

      raise ::Errors::InvalidLoginCode if login_code.length != 6

      if TwilioVerificationService.new.check_verification_token(user.phone_number, login_code)
        user
      else
        raise ::Errors::InvalidLoginCode
      end
    end

    def exchange_login_code_by_email
      # Requesting a code invalidates the user's earlier ones, so only the
      # newest active code needs checking.
      login_code = LoginCode.active.where(user_id: @user_id).order(created_at: :desc).first

      raise ::Errors::InvalidLoginCode if login_code.nil?
      raise ::Errors::InvalidLoginCode unless login_code.matches_code?(@login_code.delete("-"))

      # Claim the code in one conditional UPDATE, so if two requests submit it
      # at once, only the one that marks it used succeeds.
      now = Time.current
      claimed = LoginCode.active.where(id: login_code.id).update_all(used_at: now, updated_at: now)
      raise ::Errors::InvalidLoginCode unless claimed == 1

      login_code.user
    end

  end
end
