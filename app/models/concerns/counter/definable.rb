# Fetch the definition for a counter
# counter.definition # => Counter::Definition
module Counter::Definable
  extend ActiveSupport::Concern

  included do
    def definition= definition
      @definition = definition
    end

    # Fetch the definition for this counter
    def definition
      @definition ||= resolve_definition
    end

    private

    def resolve_definition
      return Counter::Definition.find_definition(name) if parent.nil?

      parent.class.ancestors.each do |ancestor|
        return nil if ancestor == ApplicationRecord
        next unless ancestor.respond_to?(:counter_configs)

        config = ancestor.counter_configs.find { |c| c.record_name == name }
        return config if config
      end

      nil
    end
  end
end
