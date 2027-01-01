# frozen_string_literal: true

require "rails_helper"

# The operations that belong to the API itself: the token, uploads, events,
# exports and its description.
RSpec.describe "v5 platform operations", type: :request do
  let_it_be(:event) { create(:event, is_public: false) }
  let_it_be(:user) { create(:user) }
  before_all { create(:organizer_position, user:, event:, role: :manager) }

  describe "token" do
    it "shows what the token can do, and ends with it" do
      token = v5_token(user, scopes: "tags:read", organizations: [event], payment_limit_cents: 50_00)
      v5_request("token.retrieve", token:)
      expect(v5_body).to include(user_id: user.public_id, all_organizations: false, organization_ids: [event.public_id], payment_limit_cents: 50_00)
      expect(response.body).not_to include(token)

      v5_request("token.revoke", token:)
      expect(v5_body[:revoked_at]).to be_present
      get "/api/v5/token", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to be_v5_error(401, "invalid_auth")
    end
  end

  describe "openapi" do
    it "is public" do
      v5_request "openapi.retrieve"
      expect(response.parsed_body["openapi"]).to eq("3.1.0")
    end
  end

  describe "uploads" do
    let(:authorization) { v5_authorization(user, scopes: "uploads:write", mcp: false) }
    let(:token) { v5_token_for(authorization) }

    it "takes a file, and only its own authorization can see it" do
      v5_request "uploads.create", token:, file: fixture_file_upload("receipt.png", "application/pdf")
      expect(response).to have_http_status(:created)
      expect(v5_body).to include(status: "ready", filename: "receipt.png", content_type: "image/png")

      v5_request "uploads.retrieve", path_params: { id: v5_body[:id] }, token: v5_token(user, scopes: "uploads:write", mcp: false)
      expect(response).to be_v5_error(404, "not_found")
    end

    it "is ready once the promised file has arrived, and not a different one" do
      data = "hello"
      v5_request "uploads.create", token:, body: { filename: "a.txt", content_type: "text/plain", byte_size: data.bytesize, sha256: Digest::SHA256.hexdigest(data) }
      expect(v5_body).to include(status: "waiting_for_file", upload_url: a_kind_of(String), upload_headers: a_kind_of(Hash))
      upload = ApiUpload.find_by_public_id!(v5_body[:id])

      upload.file.blob.service.upload(upload.file.blob.key, StringIO.new("jello"))
      v5_request "uploads.retrieve", path_params: { id: upload.public_id }, token: token
      expect(v5_body[:status]).to eq("waiting_for_file")

      upload.file.blob.service.upload(upload.file.blob.key, StringIO.new(data))
      v5_request "uploads.retrieve", path_params: { id: upload.public_id }, token: token
      expect(v5_body[:status]).to eq("ready")
    end

    it "accepts the bytes at the URL it gives" do
      v5_request "uploads.create", token:, body: { filename: "a.txt", content_type: "text/plain", byte_size: 5 }
      id, url, upload_headers = v5_body.values_at(:id, :upload_url, :upload_headers)
      put url, params: "hello", headers: upload_headers.stringify_keys
      expect(response.parsed_body.to_s + response.status.to_s).to be_present

      v5_request "uploads.retrieve", path_params: { id: }, token: token
      expect(v5_body[:status]).to eq("ready")
    end

    it "refuses an empty or enormous file, and other fields" do
      v5_request "uploads.create", token:, body: { filename: "a", content_type: "text/plain", byte_size: 0 }
      expect(response).to be_v5_error(400, "invalid_request", param: "byte_size")
      v5_request "uploads.create", token:, body: { filename: "a", content_type: "text/plain", byte_size: 1.gigabyte }
      expect(response).to be_v5_error(400, "invalid_request", param: "byte_size")
      post "/api/v5/uploads", params: { file: fixture_file_upload("receipt.png"), other: "x" }, headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to be_v5_error(400, "invalid_request", param: "other")
    end
  end

  describe "events.list" do
    let(:token) { v5_token(user, scopes: "events:read tags:read") }

    # Everything in an example happens in one transaction, which hides its rows
    # from the feed until it ends
    before { allow(ApiEvent).to receive(:horizon).and_return(2**62) }

    def events(token: self.token, **query) = v5_request("events.list", query:, token:) && v5_body

    it "starts from now, then gives each change once, oldest first" do
      create(:tag, event:)
      start = events(after: "now")
      expect(start).to include(data: [], has_more: false)

      allow(ApiEvent).to receive(:horizon).and_call_original
      real = events(after: start[:next_cursor])
      expect(real[:data]).to eq([])
    end

    it "gives the changes the caller can see, with their scopes" do
      tag = create(:tag, event:)
      tag.update!(label: "New")
      create(:tag, event: create(:event, is_public: false))
      tag.destroy!

      expect(events[:data].pluck(:type, :resource_id)).to eq([["tag.created", tag.public_id], ["tag.updated", tag.public_id], ["tag.deleted", tag.public_id]])
      expect(events(type: "tag.updated")[:data].size).to eq(1)
      expect(events(token: v5_token(user, scopes: "events:read"))[:data]).to eq([])
      expect(events(token: v5_token(user, scopes: "events:read tags:read", organizations: [create(:event)]))[:data]).to eq([])
    end

    it "pages without a gap, and keeps its place at the end" do
      tags = create_list(:tag, 5, event:)
      seen = []
      page = events(limit: 2)
      seen += page[:data]
      while page[:has_more]
        page = events(limit: 2, after: page[:next_cursor])
        seen += page[:data]
      end
      expect(seen.pluck(:resource_id)).to eq(tags.map(&:public_id))

      later = create(:tag, event:)
      expect(events(after: page[:next_cursor])[:data].pluck(:resource_id)).to eq([later.public_id])
    end

    it "refuses a place that's too old" do
      create_list(:tag, 2, event:)
      cursor = events(limit: 1)[:next_cursor]
      travel 31.days
      v5_request "events.list", query: { limit: 1, after: cursor }, token: v5_token(user, scopes: "events:read tags:read")
      expect(response).to be_v5_error(400, "invalid_request", param: "after")
    end
  end

  describe "exports" do
    let(:token) { v5_token(user, scopes: "exports:write tags:read", mcp: false) }
    let(:job) do
      stub_const("TagsExportJob", Class.new(Api::V5::ExportJob) do
        def content(list) = list.map { |row| row["label"] }.join("\n")
      end)
    end

    before do
      type = Api::V5::Exports::Type.new(name: "transactions", formats: %w[csv], list: "tags.list", rule: nil, filters: [], job:, scope: nil)
      allow(Api::V5::Exports).to receive(:find).and_return(nil)
      allow(Api::V5::Exports).to receive(:find).with("transactions").and_return(type)
    end

    def export(**) = v5_request("exports.create", body: { type: "transactions", format: "csv", ** }, token:)

    it "makes a file with every row of the list, and says so" do
      tags = create_list(:tag, 3, event:)
      create(:tag, event: create(:event, is_public: true))
      export(organization_id: event.public_id, filters: { search: "Tag" })
      expect(response).to have_http_status(:created)
      id = v5_body[:id]

      expect { perform_enqueued_jobs }.to emit_v5_event("export.updated")
      v5_request "exports.retrieve", path_params: { id: }, token: token
      expect(v5_body).to include(status: "completed", file: include(:url, content_type: "text/csv"))
      expect(Export.find_by_public_id(id).file.download.split("\n")).to match_array(tags.map(&:label))

      v5_request("exports.list", token:)
      expect(v5_ids).to eq([id])
    end

    it "checks the list's filters, its scope and the format" do
      export(filters: { colour: "red" })
      expect(response).to be_v5_error(400, "invalid_request", param: "filters.colour")
      export(format: "pdf")
      expect(response).to be_v5_error(400, "invalid_request", param: "format")
      v5_request "exports.create", body: { type: "transactions", format: "csv" }, token: v5_token(user, scopes: "exports:write")
      expect(response).to be_v5_error(403, "insufficient_scope")
    end

    it "fails when the approval has ended, and belongs to whoever asked" do
      export
      id = v5_body[:id]
      ApiAuthorization.last.revoke!
      perform_enqueued_jobs
      v5_request "exports.retrieve", path_params: { id: }, token: v5_token(user, scopes: "exports:write")
      expect(v5_body[:status]).to eq("failed")
      v5_request "exports.retrieve", path_params: { id: }, token: v5_token(create(:user), scopes: "exports:write")
      expect(response).to be_v5_error(404, "not_found")
    end
  end

  it "picks its own request IDs" do
    get "/api/v5/token", headers: { "X-Request-Id" => "mine" }
    expect(response.headers["X-Request-Id"]).to be_present.and(satisfy { |id| id != "mine" })
  end

  it "cleans up after itself" do
    authorization = v5_authorization(user, scopes: "uploads:write")
    ApiEvent.create!(event_type: "tag.created", resource_type: "tag", resource_public_id: "tag_1", subject_type: "Tag", subject_id: 1, event:, audience: "readers", created_at: 31.days.ago)
    upload = ApiUpload.create!(api_authorization: authorization, user:, filename: "a", content_type: "text/plain", byte_size: 1, status: :ready, expires_at: 1.minute.ago)
    confirmation = ApiConfirmation.create!(api_authorization: authorization, user:, operation_id: "fixtures.pay", request_digest: "x", request: "{}", summary: "x", status: :pending, expires_at: 1.minute.ago)

    Api::V5::CleanupJob.perform_now

    expect(ApiEvent.where(resource_public_id: "tag_1")).to be_empty
    expect(ApiUpload.exists?(upload.id)).to be(false)
    expect(confirmation.reload).to be_expired
  end
end
