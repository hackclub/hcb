# frozen_string_literal: true

class LoginCodeMailer < ApplicationMailer
  # Ahoy stores subjects in plaintext so admins can search them. Login codes
  # are credentials, so the stored copy leaves the code out. The email itself
  # still shows it. (Ahoy applies `extra` after copying the email's subject.)
  has_history extra: { subject: "HCB Login Code: •••-•••" }

  def send_code(email_address, pretty_login_code)
    @pretty_login_code = pretty_login_code
    @delivery_reason = "a login code was requested for this email address on HCB."

    mail(to: email_address, subject: "HCB Login Code: #{@pretty_login_code}")
  end

end
