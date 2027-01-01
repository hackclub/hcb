# frozen_string_literal: true

require "rails_helper"

# Rules for v5 API code that no other check would catch. Each one reads the
# source, so comments and strings don't count.
module V5Lint
  # Walks a syntax tree and collects { "line N: problem" }.
  class Visitor < Prism::Visitor
    attr_reader :problems

    def self.problems(source)
      visitor = new
      visitor.visit(Prism.parse(source).value)
      visitor.problems
    end

    def initialize
      @problems = []
      super
    end

    private

    def problem(node, message)
      @problems << "line #{node.location.start_line}: #{message}"
    end

    def constant_name(node)
      node.full_name.delete_prefix("::") if node.respond_to?(:full_name)
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      nil
    end

  end

  # Anywhere in v5 code: staff access comes from policies.
  class StaffChecks < Visitor
    FORBIDDEN = %i[admin? auditor? scoped_user].freeze

    def visit_call_node(node)
      problem(node, "ask a policy instead of `#{node.name}`") if FORBIDDEN.include?(node.name)
      super
    end

    def visit_constant_read_node(node)
      problem(node, "don't use ApiAdminContext") if node.name == :ApiAdminContext
      super
    end

  end

  class Controllers < Visitor
    def visit_call_node(node)
      case node.name
      when :skip_before_action, :skip_around_action, :skip_after_action
        problem(node, "don't skip callbacks")
      when :authorize!
        problem(node, "use the v5 loading helpers instead of `authorize!`")
      when :render
        problem(node, "render a jbuilder template instead of `render json:`") if keyword?(node, :json)
      when :rescue_from
        problem(node, "rescue a specific error") if node.arguments&.arguments&.any? { |argument| catch_all?(argument) }
      end
      super
    end

    def visit_rescue_node(node)
      problem(node, "rescue a specific error") if node.exceptions.empty? || node.exceptions.any? { |exception| catch_all?(exception) }
      super
    end

    def visit_rescue_modifier_node(node)
      problem(node, "rescue a specific error")
      super
    end

    def visit_constant_path_node(node)
      if constant_name(node)&.match?(/\A(Api::)?V4(::|\z)/)
        problem(node, "don't use Api::V4")
      else
        super
      end
    end

    private

    def keyword?(node, name)
      node.arguments&.arguments.to_a.grep(Prism::KeywordHashNode).flat_map(&:elements).any? do |element|
        element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == name.to_s
      end
    end

    def catch_all?(node)
      %w[StandardError Exception].include?(constant_name(node))
    end

  end

  # A partial writes every field but the ID and the type through a helper, which
  # asks the policy. The block of `v5_group` has already been asked about.
  class ObjectPartials < Visitor
    def visit_call_node(node)
      return if node.name == :v5_group

      if node.receiver.try(:name) == :json && !%i[id object].include?(node.name)
        problem(node, "use a v5 helper instead of `json.#{node.name}`")
      end
      super
    end

  end

  # Allows top-level resources with POST member actions, and the few other forms
  # listed below.
  class Routes < Visitor
    CATCH_ALL = 'match "*path", to: "not_found#show", via: :all'
    SPECIFICATION = 'get "openapi.json", to: "openapi#retrieve"'

    def visit_call_node(node)
      return super unless node.name == :namespace && first_argument(node) == :v5

      check_all(node) { |route| check_route(route) }
      problem(node, "end with `#{CATCH_ALL}`") if statements(node).last&.slice != CATCH_ALL
    end

    private

    def check_route(node)
      return if [CATCH_ALL, SPECIFICATION].include?(node.slice)
      return problem(node, "only resources, not `#{node.name}`") unless %i[resources resource].include?(node.name)

      check_all(node) { |child| check_child(child, parent: node) }
    end

    def check_child(node, parent:)
      name = first_argument(parent)

      case node.name
      when :member
        check_all(node) do |action|
          next if action.name == :post || (parent.name == :resource && name == :user && action.slice == "get :app_icons")

          problem(action, "member actions are POST")
        end
      when :collection
        check_all(node) do |action|
          next if action.slice == "get :summary" || name == :fixtures || (name == :reimbursement_reports && action.slice == "post :invite")

          problem(action, "this collection route isn't allowed")
        end
      else
        return if parent.name == :resource && name == :token && node.slice == "post :revoke"

        problem(node, "don't put `#{node.name}` inside a resource")
      end
    end

    # Looks inside conditions too, so one can't hide a route.
    def check_all(node, &check)
      statements(node).each do |statement|
        case statement
        when Prism::CallNode then check.call(statement)
        when Prism::IfNode, Prism::UnlessNode then check_branches(statement, &check)
        else problem(statement, "only plain routes")
        end
      end
    end

    def check_branches(node, &check)
      node.statements&.body.to_a.grep(Prism::CallNode).each(&check)
      problem(node, "no else branches") if node.try(:subsequent) || node.try(:else_clause)
    end

    def statements(node)
      node.block.try(:body)&.body.to_a
    end

    def first_argument(node)
      node.arguments&.arguments&.first.try(:unescaped)&.to_sym
    end

  end

  # The build adds these from the controllers, so they can't be written by hand.
  module Yaml
    SHARED_PARAMETERS = %w[limit after sort_order expand].freeze

    def self.problems(source)
      walk(YAML.safe_load(source, aliases: true))
    end

    def self.walk(node, parent = nil)
      case node
      when Array then node.flat_map { |item| walk(item, parent) + (parent == "parameters" ? parameter_problems(item) : []) }
      when Hash
        node.flat_map do |key, value|
          # Keys of `properties` are field names, and examples are data
          next [] if %w[example examples].include?(key) && parent != "properties"

          forbidden = parent != "properties" && (key == "security" || key.to_s.start_with?("x-hcb-"))
          (forbidden ? ["don't write `#{key}`"] : []) + walk(value, parent == "properties" ? nil : key)
        end
      else []
      end
    end

    def self.parameter_problems(parameter)
      name = parameter["name"] || parameter["$ref"].to_s.split("/").last
      SHARED_PARAMETERS.include?(name) ? ["don't write the `#{name}` parameter"] : []
    end
  end
end

RSpec.describe "v5 API code" do
  def problems(linter, *globs, except: [])
    files = globs.flat_map { |glob| Rails.root.glob(glob) }.map { |file| file.relative_path_from(Rails.root).to_s } - except

    files.flat_map { |file| linter.problems(Rails.root.join(file).read).map { |problem| "#{file}: #{problem}" } }
  end

  describe "the code itself" do
    it "follows the controller rules" do
      # The catch-all skips every check, so that unknown paths are always a 404
      except = ["app/controllers/api/v5/not_found_controller.rb"]

      expect(problems(V5Lint::Controllers, "app/controllers/api/v5/**/*.rb", except:)).to be_empty
    end

    it "asks policies about staff" do
      globs = ["app/controllers/api/v5/**/*.rb", "app/controllers/concerns/api/v5/**/*.rb", "app/lib/api/v5/**/*.rb", "app/helpers/api/v5/**/*.rb", "app/views/api/v5/**/*.jbuilder"]

      expect(problems(V5Lint::StaffChecks, *globs)).to be_empty
    end

    it "writes object fields through the helpers" do
      # shared/ holds the partials for things that aren't records with a policy
      except = Rails.root.glob("app/views/api/v5/shared/*").map { |file| file.relative_path_from(Rails.root).to_s }

      expect(problems(V5Lint::ObjectPartials, "app/views/api/v5/**/_*.json.jbuilder", except:)).to be_empty
    end

    it "uses only the allowed routes" do
      expect(problems(V5Lint::Routes, "config/routes/api_v5.rb")).to be_empty
    end

    it "leaves generated keys out of the hand-written YAML" do
      expect(problems(V5Lint::Yaml, "openapi/v5/resources/**/*.yml")).to be_empty
    end
  end

  describe "the rules" do
    {
      "skip_before_action"         => "skip_before_action :authenticate!",
      "skip_around_action"         => "skip_around_action :record_idempotent_result",
      "skip_after_action"          => "skip_after_action :verify_authorized",
      "render json:"               => "def show = render(json: @tag)",
      "render json: with a status" => "def show\n  render status: :ok, json: {}\nend",
      "authorize!"                 => "def show = authorize!(@tag)",
      "rescue StandardError"       => "def show\n  a\nrescue StandardError => e\n  b\nend",
      "rescue Exception"           => "def show\n  a\nrescue ::Exception\n  b\nend",
      "rescue with no class"       => "def show\n  a\nrescue => e\n  b\nend",
      "an inline rescue"           => "def show = (a rescue b)",
      "rescue_from StandardError"  => "rescue_from StandardError, with: :oops",
      "Api::V4"                    => "include Api::V4::Pagination",
      "Api::V4 from the top level" => "include ::Api::V4::Pagination",
      "Api::V4 by its short name"  => "include V4::Pagination",
    }.each do |name, source|
      it "refuse #{name} in a controller" do
        expect(V5Lint::Controllers.problems(source).size).to eq(1)
      end
    end

    it "accept an ordinary controller" do
      source = <<~RUBY
        # skip_before_action, authorize! and Api::V4 in a comment are fine
        class Api::V5::TagsController < Api::V5::ApplicationController
          def update
            @tag.update!(v5_params)
            render :show
          rescue Stripe::CardError => e
            raise Api::V5::Error.provider_declined
          end
        end
      RUBY

      expect(V5Lint::Controllers.problems(source)).to be_empty
    end

    ["user.admin?", "current_user.admin?", "user.auditor?", "scoped_user", "ApiAdminContext.new"].each do |source|
      it "refuse #{source}" do
        expect(V5Lint::StaffChecks.problems(source).size).to eq(1)
      end
    end

    ["json.label tag.label", "json.merge! tag.attributes", 'json.set! "label", 1', "json.owner do\n  json.id 1\nend"].each do |source|
      it "refuse `#{source.lines.first.chomp}` in an object partial" do
        expect(V5Lint::ObjectPartials.problems(source).size).to eq(1)
      end
    end

    it "accept an ordinary object partial" do
      source = <<~RUBY
        json.id tag.public_id
        json.object "tag"
        v5_fields json, tag, :label, :color
        v5_field(json, tag, :web_url) { web_url_for(tag) }
        v5_group(json, tag, :bank_details, as: :bank) do
          json.last4 tag.last4
        end
      RUBY

      expect(V5Lint::ObjectPartials.problems(source)).to be_empty
    end

    def route_problems(body)
      V5Lint::Routes.problems(<<~RUBY)
        namespace :api do
          namespace :v5, defaults: { format: :json } do
            #{body}
            match "*path", to: "not_found#show", via: :all
          end
        end
      RUBY
    end

    {
      "top-level resources"          => "resources :tags, only: [:index, :show, :create, :update, :destroy]",
      "a singleton"                  => 'resource :user, only: [:show, :update], controller: "user"',
      "an organization's singleton"  => "resources :card_grant_settings, only: [:show, :update]",
      "POST member actions"          => "resources(:cards, only: [:show]) { member { post :freeze; post :unfreeze } }",
      "the specification"            => 'get "openapi.json", to: "openapi#retrieve"',
      "revoking the token"           => "resource(:token, only: [:show]) { post :revoke }",
      "a summary"                    => "resources(:invoices, only: [:index]) { collection { get :summary } }",
      "inviting to a report"         => "resources(:reimbursement_reports, only: [:index]) { collection { post :invite } }",
      "the app icons"                => "resource(:user, only: [:show]) { member { get :app_icons } }",
      "a route for some environment" => "resources(:fixtures, only: [:index]) if Rails.env.test?",
    }.each do |name, body|
      it "accept #{name} in the routes" do
        expect(route_problems(body)).to be_empty
      end
    end

    {
      "nested resources"                 => "resources(:events, only: [:show]) { resources :tags, only: [:index] }",
      "PUT"                              => 'put "tags/:id", to: "tags#update"',
      "PUT member actions"               => "resources(:cards, only: [:show]) { member { put :freeze } }",
      "GET member actions"               => "resources(:cards, only: [:show]) { member { get :history } }",
      "a loose GET"                      => 'get "me", to: "user#show"',
      "another catch-all"                => 'match "*path", to: "tags#index", via: :all',
      "other collection routes"          => "resources(:cards, only: [:show]) { collection { post :invite } }",
      "POST directly inside a resource"  => "resources(:cards, only: [:show]) { post :revoke }",
      "scopes"                           => 'scope("admin") { resources :tags, only: [:index] }',
      "a forbidden route in a condition" => 'if Rails.env.test?; put "tags/:id", to: "tags#update"; end',
      "other code"                       => "RESOURCES = [:tags]",
    }.each do |name, body|
      it "refuse #{name} in the routes" do
        expect(route_problems(body).size).to eq(1)
      end
    end

    it "refuse routes that don't end with the catch-all" do
      expect(V5Lint::Routes.problems("namespace(:v5) { resources :tags, only: [:index] }").size).to eq(1)
    end

    {
      "security"                 => "operations: { tags.list: { security: [] } }",
      "x-hcb- keys"              => "operations: { tags.list: { x-hcb-scope: tags } }",
      "the limit parameter"      => "operations: { tags.list: { parameters: [{ name: limit, in: query }] } }",
      "the after parameter"      => "operations: { tags.list: { parameters: [{ name: after, in: query }] } }",
      "the sort_order parameter" => "operations: { tags.list: { parameters: [{ name: sort_order, in: query }] } }",
      "the expand parameter"     => "operations: { tags.list: { parameters: [{ name: expand, in: query }] } }",
      "a shared parameter"       => 'operations: { tags.list: { parameters: [{ $ref: "../components/parameters.yml#/limit" }] } }',
    }.each do |name, source|
      it "refuse #{name} in the YAML" do
        expect(V5Lint::Yaml.problems(source).size).to eq(1)
      end
    end

    it "accept fields and examples with those names in the YAML" do
      source = <<~YAML
        schema: { properties: { security: { type: string }, limit: { type: integer } } }
        operations: { tags.list: { parameters: [{ name: organization_id, in: query }], examples: { default: { security: none } } } }
      YAML

      expect(V5Lint::Yaml.problems(source)).to be_empty
    end
  end
end
