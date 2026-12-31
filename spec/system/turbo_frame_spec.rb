# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Turbo frames", type: :system do
  let(:user) { create(:user) }

  # Sends the start of a frame's response, then the rest a while later, so the frame can be removed in between.
  # Capybara starts a separate server for each app, so the stand-in only serves this spec.
  around do |example|
    original = Capybara.app
    rails = Rails.application
    Capybara.app = lambda do |env|
      next rails.call(env) unless env["PATH_INFO"] == "/slow_frame"

      body = Enumerator.new do |chunks|
        chunks << %(<html><head></head><body><turbo-frame id="slow">)
        sleep 2 # well past the removal, even on a slow runner
        chunks << "Loaded</turbo-frame></body></html>"
      end
      [200, { "content-type" => "text/html; charset=utf-8" }, body]
    end
    example.run
  ensure
    Capybara.app = original
  end

  before do
    sign_in(user)
    visit my_reimbursements_path
  end

  # Like a popover closing or loading something else before its transaction arrives
  it "raises no error when a frame is removed while its response is still arriving" do
    execute_script(<<~JS)
      document.addEventListener('turbo:before-fetch-response', ({ target }) => {
        if (target.id === 'slow') setTimeout(() => target.remove(), 200)
      })
      document.body.insertAdjacentHTML('beforeend', '<turbo-frame id="slow" src="/slow_frame"></turbo-frame>')
    JS

    expect(page).to have_no_css("turbo-frame#slow", visible: :all)
    # Gives a rejected read of the response time to surface as an uncaught error
    expect(evaluate_async_script("setTimeout(() => arguments[0](true), 1000)")).to be(true)
  end
end
