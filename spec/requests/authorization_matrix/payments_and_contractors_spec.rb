# frozen_string_literal: true

require "rails_helper"

# Who can open the payments, contractors and payroll pages today, and the
# rule and record each one asks about, so reworking PayeePolicy,
# PaymentPolicy, Payroll::PositionPolicy, Payroll::InvoicePolicy,
# EmployeePolicy and Employee::PaymentPolicy can't change it unnoticed.
RSpec.describe "Authorization matrix: payments, contractors and payroll", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  managers = %i[manager parent_manager admin]
  payments_flags = %i[payments_contractors_refresh_2026_06_26]
  contractors_flags = %i[payments_contractors_refresh_2026_06_26 contractors_2026_12_29]

  before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

  describe "GET /:id/payees" do
    role_matrix(interface: :web, allowed: managers, flags: payments_flags,
                authorizes: ->(event) { [:index?, event] }) do |_user, event|
      get event_payees_path(event)
    end
  end

  describe "GET /:id/payees/check_email" do
    role_matrix(interface: :web, allowed: managers, flags: payments_flags,
                authorizes: ->(event) { [:create_payment?, event] }) do |_user, event|
      get check_email_event_payees_path(event, email: "someone@example.com")
    end
  end

  describe "POST /:id/payees/:id/archive" do
    role_matrix(interface: :web, allowed: managers, flags: payments_flags, allowed_redirect: /\/payments\/new/,
                authorizes: ->(_event) { [:archive?, @payee] }) do |_user, event|
      @payee = create(:payee, event:)
      post archive_event_payee_path(event, @payee, destination: "payments")
    end
  end

  describe "GET /:id/payments/new" do
    role_matrix(interface: :web, allowed: org_members, flags: payments_flags,
                authorizes: ->(event) { [:new?, event] }) do |_user, event|
      get new_event_payment_path(event)
    end
  end

  describe "GET /payments/:id" do
    # Members of the org itself, not of its parent.
    role_matrix(interface: :web, allowed: %i[reader member manager auditor admin], flags: payments_flags,
                authorizes: ->(_event) { [:show?, @payment] }) do |_user, event|
      get payment_path(@payment = create(:payment, payee: create(:payee, event:)))
    end
  end

  describe "POST /payments/:id/cancel" do
    role_matrix(interface: :web, allowed: managers, flags: payments_flags, allowed_redirect: /\A\/payments\//,
                authorizes: ->(_event) { [:cancel?, @payment] }) do |_user, event|
      post cancel_payment_path(@payment = create(:payment, payee: create(:payee, event:)))
    end
  end

  # v4 ignores transparency, and staff powers come from the token's admin scopes.
  describe "v4" do
    team = org_members - %i[auditor admin]
    team_managers = managers - %i[admin]
    staff = %i[auditor admin admin_pretending]
    transparent = -> { authz_org(:with_positive_balance, transparent: true) }

    # The endpoint's matrix with a plain token on a transparent org, then staff
    # with an admin token.
    define_singleton_method(:v4_matrix) do |allowed:, staff_allowed:, admin_scopes:, authorizes:, &request|
      role_matrix(interface: :v4, allowed:, org: transparent, flags: payments_flags, authorizes:) do |user, event|
        instance_exec(event, authz_v4_headers(user), &request)
      end

      describe "with a #{admin_scopes} token" do
        role_matrix(interface: :v4, allowed: staff_allowed, personas: staff + %i[outsider], org: transparent, flags: payments_flags) do |user, event|
          instance_exec(event, authz_v4_headers(user, scopes: admin_scopes), &request)
        end
      end
    end

    describe "GET /payments" do
      v4_matrix(allowed: team, staff_allowed: staff, admin_scopes: "read admin:read",
                authorizes: ->(event) { [:payments_in_v4?, event] }) do |event, headers|
        get api_v4_payments_path(organization_id: event.public_id), headers:
      end
    end

    describe "GET /payments/:id" do
      v4_matrix(allowed: team, staff_allowed: staff, admin_scopes: "read admin:read",
                authorizes: ->(_event) { [:show_in_v4?, @payment] }) do |event, headers|
        @payment = create(:payment, payee: create(:payee, event:))
        get api_v4_payment_path(@payment.public_id), headers:
      end

      it "refuses the recipient, who sees it on the web" do
        recipient = create(:user)
        payment = create(:payment, payee: create(:payee, legal_entity: create(:legal_entity, users: [recipient])))

        get api_v4_payment_path(payment.public_id), headers: authz_v4_headers(recipient)

        expect(response).to have_http_status(:forbidden)
      end
    end

    describe "POST /payments" do
      v4_matrix(allowed: team_managers, staff_allowed: %i[admin admin_pretending], admin_scopes: "write admin:write",
                authorizes: ->(event) { [:create?, event] }) do |event, headers|
        file = Rack::Test::UploadedFile.new(file_fixture("receipt.png"), "image/png")
        post api_v4_payments_path, params: { organization_id: event.public_id, payment: { payee_id: create(:payee, event:).public_id, amount_cents: 10_00, purpose: "Snacks", file: } }, headers:
      end
    end

    describe "POST /payments/:id/cancel" do
      v4_matrix(allowed: team_managers, staff_allowed: %i[admin admin_pretending], admin_scopes: "write admin:write",
                authorizes: ->(_event) { [:cancel?, @payment] }) do |event, headers|
        @payment = create(:payment, payee: create(:payee, event:))
        post cancel_api_v4_payment_path(@payment.public_id), headers:
      end
    end

    describe "GET /payees" do
      v4_matrix(allowed: team_managers, staff_allowed: %i[admin admin_pretending], admin_scopes: "read admin:read admin:write",
                authorizes: ->(event) { [:index?, event] }) do |event, headers|
        get api_v4_payees_path(organization_id: event.public_id), headers:
      end
    end

    describe "GET /payees/:id" do
      v4_matrix(allowed: team, staff_allowed: staff, admin_scopes: "read admin:read",
                authorizes: ->(_event) { [:show?, @payee] }) do |event, headers|
        get api_v4_payee_path((@payee = create(:payee, event:)).public_id), headers:
      end
    end

    describe "POST /payees" do
      v4_matrix(allowed: team_managers, staff_allowed: %i[admin admin_pretending], admin_scopes: "write admin:write",
                authorizes: ->(_event) { [:create?, Payee] }) do |event, headers|
        post api_v4_payees_path, params: { organization_id: event.public_id, payee: { name: "Orpheus", email: "orpheus@hackclub.com" } }, headers:
      end
    end

    describe "PATCH /payees/:id" do
      v4_matrix(allowed: team_managers, staff_allowed: %i[admin admin_pretending], admin_scopes: "write admin:write",
                authorizes: ->(_event) { [:update?, @payee] }) do |event, headers|
        patch api_v4_payee_path((@payee = create(:payee, event:)).public_id), params: { payee: { name: "Heidi" } }, headers:
      end
    end

    describe "POST /payees/:id/archive" do
      v4_matrix(allowed: team_managers, staff_allowed: %i[admin admin_pretending], admin_scopes: "write admin:write",
                authorizes: ->(_event) { [:archive?, @payee] }) do |event, headers|
        post archive_api_v4_payee_path((@payee = create(:payee, event:)).public_id), headers:
      end
    end
  end

  describe "GET /:id/payroll_positions/new" do
    role_matrix(interface: :web, allowed: org_members, flags: contractors_flags,
                authorizes: ->(event) { [:new?, event] }) do |_user, event|
      get new_event_payroll_position_path(event)
    end
  end

  describe "GET /payroll_positions/:id" do
    role_matrix(interface: :web, allowed: org_members, flags: contractors_flags,
                authorizes: ->(_event) { [:view_details?, @position] }) do |_user, event|
      get payroll_position_path(@position = create(:payroll_position, payee: create(:payee, event:)))
    end
  end

  describe "GET /payroll_positions/:id/edit" do
    role_matrix(interface: :web, allowed: managers, flags: contractors_flags,
                authorizes: ->(_event) { [:edit?, @position] }) do |_user, event|
      get edit_payroll_position_path(@position = create(:payroll_position, payee: create(:payee, event:)))
    end
  end

  describe "POST /payroll_positions/:id/terminate" do
    role_matrix(interface: :web, allowed: managers, flags: contractors_flags, allowed_redirect: /\/contractors|\/payroll_positions\//,
                authorizes: ->(_event) { [:terminate?, @position] }) do |_user, event|
      post terminate_payroll_position_path(@position = create(:payroll_position, payee: create(:payee, event:)))
    end
  end

  describe "GET /payroll_invoices/:id" do
    role_matrix(interface: :web, allowed: org_members, flags: contractors_flags,
                authorizes: ->(_event) { [:view_review?, @invoice] }) do |_user, event|
      position = create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded)
      @invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, currency: "USD",
                                           start_date: position.start_date, end_date: position.start_date + 6.days)
      get payroll_invoice_path(@invoice)
    end
  end

  describe "POST /payroll_invoices/:id/reject" do
    role_matrix(interface: :web, allowed: managers, flags: contractors_flags, allowed_redirect: /\A\/payroll_invoices\//,
                authorizes: ->(_event) { [:reject?, @invoice] }) do |_user, event|
      position = create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded)
      @invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, currency: "USD",
                                           start_date: position.start_date, end_date: position.start_date + 6.days)
      post reject_payroll_invoice_path(@invoice)
    end
  end

  describe "GET /employees/:id" do
    role_matrix(interface: :web, allowed: org_members,
                flags: %i[payroll_2025_02_13],
                authorizes: ->(_event) { [:show?, @employee] }) do |_user, event|
      get employee_path(@employee = Employee.create!(event:, entity: create(:user)))
    end
  end

  describe "POST /employees/:id/terminate" do
    role_matrix(interface: :web, allowed: managers, allowed_redirect: /\/employees/,
                flags: %i[payroll_2025_02_13],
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
