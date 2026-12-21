# frozen_string_literal: true

require "rails_helper"

# Who can open the payments, contractors and payroll pages today, and the
# rule and record each one asks about, so reworking PayeePolicy,
# PaymentPolicy, Payroll::PositionPolicy, Payroll::InvoicePolicy,
# EmployeePolicy and Employee::PaymentPolicy can't change it unnoticed.
RSpec.describe "Authorization matrix: payments, contractors and payroll", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  managers = %i[manager parent_manager admin]
  payments_flag = ->(event) { Flipper.enable(:payments_contractors_refresh_2026_06_26, event) }

  before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

  describe "GET /:id/payees" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag,
                authorizes: ->(event) { [:index?, event] }) do |_user, event|
      get event_payees_path(event)
    end
  end

  describe "GET /:id/payees/check_email" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag,
                authorizes: ->(event) { [:create_payment?, event] }) do |_user, event|
      get check_email_event_payees_path(event, email: "someone@example.com")
    end
  end

  describe "POST /:id/payees/:id/archive" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag, allowed_redirect: /\/payments\/new/,
                authorizes: ->(_event) { [:archive?, @payee] }) do |_user, event|
      @payee = create(:payee, event:)
      post archive_event_payee_path(event, @payee, destination: "payments")
    end
  end

  describe "GET /:id/payments/new" do
    role_matrix(interface: :web, allowed: org_members, org_flags: payments_flag,
                authorizes: ->(event) { [:new?, event] }) do |_user, event|
      get new_event_payment_path(event)
    end
  end

  describe "GET /payments/:id" do
    # Members of the org itself, not of its parent.
    role_matrix(interface: :web, allowed: %i[reader member manager auditor admin], org_flags: payments_flag,
                authorizes: ->(_event) { [:show?, @payment] }) do |_user, event|
      get payment_path(@payment = create(:payment, payee: create(:payee, event:)))
    end
  end

  describe "POST /payments/:id/cancel" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag, allowed_redirect: /\A\/payments\//,
                authorizes: ->(_event) { [:cancel?, @payment] }) do |_user, event|
      post cancel_payment_path(@payment = create(:payment, payee: create(:payee, event:)))
    end
  end

  describe "GET /:id/payroll_positions/new" do
    role_matrix(interface: :web, allowed: org_members, org_flags: payments_flag,
                authorizes: ->(event) { [:new?, event] }) do |_user, event|
      get new_event_payroll_position_path(event)
    end
  end

  describe "GET /payroll_positions/:id" do
    role_matrix(interface: :web, allowed: org_members, org_flags: payments_flag,
                authorizes: ->(_event) { [:show?, @position] }) do |_user, event|
      get payroll_position_path(@position = create(:payroll_position, payee: create(:payee, event:)))
    end
  end

  describe "GET /payroll_positions/:id/edit" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag,
                authorizes: ->(_event) { [:edit?, @position] }) do |_user, event|
      get edit_payroll_position_path(@position = create(:payroll_position, payee: create(:payee, event:)))
    end
  end

  describe "POST /payroll_positions/:id/terminate" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag, allowed_redirect: /\/contractors|\/payroll_positions\//,
                authorizes: ->(_event) { [:terminate?, @position] }) do |_user, event|
      post terminate_payroll_position_path(@position = create(:payroll_position, payee: create(:payee, event:)))
    end
  end

  describe "GET /payroll_invoices/:id" do
    role_matrix(interface: :web, allowed: org_members, org_flags: payments_flag,
                authorizes: ->(_event) { [:show?, @invoice] }) do |_user, event|
      position = create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded)
      @invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, currency: "USD",
                                           start_date: position.start_date, end_date: position.start_date + 6.days)
      get payroll_invoice_path(@invoice)
    end
  end

  describe "POST /payroll_invoices/:id/reject" do
    role_matrix(interface: :web, allowed: managers, org_flags: payments_flag, allowed_redirect: /\A\/payroll_invoices\//,
                authorizes: ->(_event) { [:reject?, @invoice] }) do |_user, event|
      position = create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded)
      @invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, currency: "USD",
                                           start_date: position.start_date, end_date: position.start_date + 6.days)
      post reject_payroll_invoice_path(@invoice)
    end
  end

  describe "GET /employees/:id" do
    role_matrix(interface: :web, allowed: org_members,
                org_flags: ->(event) { Flipper.enable(:payroll_2025_02_13, event) },
                authorizes: ->(_event) { [:show?, @employee] }) do |_user, event|
      get employee_path(@employee = Employee.create!(event:, entity: create(:user)))
    end
  end

  describe "POST /employees/:id/terminate" do
    role_matrix(interface: :web, allowed: managers, allowed_redirect: /\/employees/,
                org_flags: ->(event) { Flipper.enable(:payroll_2025_02_13, event) },
                authorizes: ->(_event) { [:terminate?, @employee] }) do |_user, event|
      @employee = Employee.create!(event:, entity: create(:user))
      post employee_terminate_path(@employee)
    end
  end

  describe "POST /employees/:id/onboard" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: /\/admin\/employees/,
                authorizes: ->(_event) { [:onboard?, @employee] }) do |_user, event|
      post employee_onboard_path(@employee = Employee.create!(event:, entity: create(:user)), gusto_id: "g1")
    end
  end
end
