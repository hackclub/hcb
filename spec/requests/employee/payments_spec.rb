# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Employee payments", type: :request do
  let(:manager) { create(:user) }
  let(:event) { create(:event, organizers: [manager]) }

  before do
    Flipper.enable(:payroll_2025_02_13, event)
    session = create(:user_session, user: manager, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def payment_for(user)
    payment = Employee.create!(event:, entity: user).payments.create!(title: "Hours", amount_cents: 50_00)
    Receipt.create!(receiptable: payment, user:, file: fixture_file_upload("receipt.png", "image/png"))
    payment
  end

  describe "reviewing" do
    it "lets a manager review someone else's payment" do
      payment = payment_for(create(:user))

      get event_employees_path(event)
      expect(response.body).to include("Process", "Approve payment")

      post employee_payment_review_path(payment), params: { rejected: true }
      expect(payment.reload).to be_rejected
      expect(payment.reviewed_by).to eq(manager)
    end

    it "lets a manager approve someone else's payment" do
      payment = payment_for(create(:user))

      post employee_payment_review_path(payment), params: { approved: true, review_message: "Great work!" }

      expect(response).to redirect_to(event_employees_path(event))
      expect(flash[:success]).to eq("Payment approved.")
      expect(payment.reload).to be_approved
      expect(payment.reviewed_by).to eq(manager)
      expect(payment.review_message).to eq("Great work!")

      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it "refuses to approve a payment while the organization is frozen" do
      payment = payment_for(create(:user))
      event.update!(financially_frozen: true)

      post employee_payment_review_path(payment), params: { approved: true, review_message: "Great work!" }

      expect(response).to redirect_to(event_employees_path(event))
      expect(flash[:error]).to eq("This payment can't be approved, #{event.name} is currently frozen.")
      expect(payment.reload).to be_submitted
      expect(payment.reviewed_by).to be_nil
      expect(payment.review_message).to be_nil
    end

    it "refuses to review a payment twice" do
      payment = payment_for(create(:user))
      reviewer = create(:user)
      payment.update!(reviewed_by: reviewer)
      payment.mark_rejected!

      post employee_payment_review_path(payment), params: { approved: true }

      expect(flash[:error]).to eq("This payment has already been reviewed.")
      expect(payment.reload).to be_rejected
      expect(payment.reviewed_by).to eq(reviewer)
    end

    it "doesn't let a manager approve or reject their own payment" do
      payment = payment_for(manager)

      get event_employees_path(event)
      expect(response.body).to include("employee_payment_#{payment.id}")
      expect(response.body).not_to include("Process")
      expect(response.body).not_to include("Approve payment")

      post employee_payment_review_path(payment), params: { rejected: true }
      expect(payment.reload).to be_submitted
      post employee_payment_review_path(payment), params: { approved: true }
      expect(payment.reload).to be_submitted
      expect(payment.reviewed_by).to be_nil
    end
  end

  describe "requesting" do
    it "refuses a negative amount" do
      employee = Employee.create!(event:, entity: manager)

      expect do
        post employee_payments_path, params: { employee_payment: { employee_id: employee.id, title: "Hours", amount: "-5" } }
      end.not_to change(Employee::Payment, :count)

      expect(flash[:error]).to eq("Amount must be greater than 0")
    end
  end
end
