# frozen_string_literal: true

module AgentDb
  # Every table class in app/agent_tables.
  module Registry
    DIRECTORY = Rails.root.join("app/agent_tables")

    module_function

    def tables
      Dir[DIRECTORY.join("*_table.rb")].sort.filter_map do |file|
        table = File.basename(file, ".rb").camelize.constantize
        table unless table == ApplicationTable
      end
    end

    def fetch(name)
      tables.find { |table| table.table_name == name.to_s } || raise(ArgumentError, "no agent table named #{name}")
    end

    def validate!
      tables.each(&:validate!)
    end
  end
end
