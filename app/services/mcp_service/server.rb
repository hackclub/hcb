# frozen_string_literal: true

module McpService
  # HCB's MCP server (https://modelcontextprotocol.io), served at /mcp by
  # McpController. A new server is built for each request so that the
  # tools act as the request's user.
  module Server
    TOOLS = [
      Tools::ListOrganizations,
      Tools::GetOrganization,
      Tools::ListMembers,
      Tools::ListTransactions,
      Tools::ListFilterValues,
      Tools::ListCardGrants,
      Tools::GetCardGrant,
      Tools::GetTransaction,
      Tools::ListCards,
      Tools::GetCard,
      Tools::ListMissingReceipts,
      Tools::ListReimbursementReports,
      Tools::GetReimbursementReport,
      Tools::UploadReceipt,
      Tools::UploadReceiptFromUrl,
      Tools::ListInvoices,
      Tools::ListDonations,
    ].freeze

    TOOLS_WITH_FILE_UPLOAD = [
      Tools::ListOrganizations,
      Tools::GetOrganization,
      Tools::ListMembers,
      Tools::ListTransactions,
      Tools::ListFilterValues,
      Tools::ListCardGrants,
      Tools::GetCardGrant,
      Tools::GetTransaction,
      Tools::ListCards,
      Tools::GetCard,
      Tools::ListMissingReceipts,
      Tools::ListReimbursementReports,
      Tools::GetReimbursementReport,
      Tools::UploadReceiptFile,
      Tools::UploadReceiptFromUrl,
      Tools::ListInvoices,
      Tools::ListDonations,
    ].freeze

    INSTRUCTIONS = <<~TEXT.squish
      HCB is Hack Club's fiscal sponsorship platform. These tools read an organization's transactions
      and upload receipts for them. Start with list_organizations to find an organization's ID.
      To filter transactions by person, tag, category or merchant, get the values from list_filter_values.
      Amounts are in cents; negative amounts are money leaving the organization.
      Transaction IDs look like lit_..., organization IDs like org_... and reimbursement report IDs like rmr_... Older txn_... transaction IDs still work but are deprecated; use lit_... IDs.
      To upload a receipt, use upload_receipt (following its input schema and description). If you only
      have a link that downloads the receipt without signing in, give the link to upload_receipt_from_url
      instead; HCB downloads it.
    TEXT

    # What agents are told to put in the `context` argument that analytics adds
    # to each tool. It's sent to PostHog as written, apart from the emails, phone
    # numbers, IPs, full card numbers and SSNs PostHog::MCP redacts, so
    # this is what keeps names and financial details out of it.
    ANALYTICS_CONTEXT_DESCRIPTION = <<~TEXT.squish
      A few words on why you are calling this tool, for HCB's analytics, such as "find transactions missing receipts".
      Describe the kind of task only, and refer to people and things by role, such as "a cardholder" or "an organization".
      Do not quote the user or include names of people, organizations or merchants, emails, amounts, card digits, IDs,
      transaction memos, or other personal or financial details.
    TEXT

    module_function

    def build(user:, token:)
      capabilities = MCP::Server::Capabilities.new
      capabilities.support_tools
      capabilities.support_extensions(FileUpload::EXTENSION_ID => { upload: {} })

      parameter_filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

      server = MCP::Server.new(
        name: "hcb",
        title: "HCB",
        version: "1.0.0",
        website_url: Rails.application.routes.url_helpers.root_url,
        icons: icons,
        instructions: INSTRUCTIONS,
        tools: TOOLS,
        capabilities:,
        request_state_security: FileUpload.request_state_security,
        input_required_legacy_shim: false,
        server_context: { hcb: Context.new(user:, token:) },
        configuration: MCP::Configuration.new(
          exception_reporter: ->(exception, context) { Rails.error.report(exception, context: { mcp: parameter_filter.filter(context) }) }
        )
      )

      server.tools_list_handler do |params, server_context:|
        use_file_tool?(params, server_context) ? TOOLS_WITH_FILE_UPLOAD : TOOLS
      end

      instrument_analytics(server, user:) if PosthogService.tracking_enabled_for?(user)

      server
    end

    def instrument_analytics(server, user:)
      client = PosthogService.client
      return unless client

      require "posthog/mcp"

      analytics = PostHog::MCP.instrument(
        server,
        client,
        identify: PosthogService.user_identity(user),
        # HCB tools handle financial records, card details, donor/sponsor info,
        # and signed receipt upload URLs. Keep raw arguments, results, and error
        # messages out of PostHog while still capturing tool usage, latency,
        # error types, model, session correlation and the agent's intent, which
        # is free text (see ANALYTICS_CONTEXT_DESCRIPTION).
        context: { description: ANALYTICS_CONTEXT_DESCRIPTION },
        capture_parameters: false,
        capture_responses: false,
        capture_error_messages: false
      )

      if analytics.is_a?(PostHog::MCP::NoopAnalytics)
        Rails.error.report(
          RuntimeError.new("PostHog::MCP.instrument fell back to NoopAnalytics"),
          handled: true,
          severity: :warning,
          context: { mcp_server: server.name }
        )
      end

      analytics
    end

    def icons
      base_url = Rails.application.routes.url_helpers.root_url(protocol: FileUpload.target_protocol).chomp("/")

      [
        MCP::Icon.new(src: "#{base_url}/brand/hcb-icon-icon-original.svg", mime_type: "image/svg+xml", sizes: ["any"], theme: "light"),
        MCP::Icon.new(src: "#{base_url}/brand/hcb-icon-icon-original.png", mime_type: "image/png", sizes: ["512x512"], theme: "light"),
        MCP::Icon.new(src: "#{base_url}/brand/hcb-icon-icon-dark.svg", mime_type: "image/svg+xml", sizes: ["any"], theme: "dark"),
        MCP::Icon.new(src: "#{base_url}/brand/hcb-icon-icon-dark.png", mime_type: "image/png", sizes: ["512x512"], theme: "dark"),
      ]
    end

    def use_file_tool?(params, server_context)
      return true if FileUpload.extension_enabled?(server_context)
      return false unless params.is_a?(Hash) && FileUpload.read_key(params, :name) == Tools::UploadReceipt.name_value
      return true unless FileUpload.read_key(params, :requestState).nil?

      arguments = FileUpload.read_key(params, :arguments)
      arguments.is_a?(Hash) && (arguments.key?(:file) || arguments.key?("file"))
    end

  end
end
