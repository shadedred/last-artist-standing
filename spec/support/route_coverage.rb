# frozen_string_literal: true

# rubocop:disable RSpec/Output, Metrics/AbcSize -- an opt-in report printed after the suite

# ROUTE_COVERAGE=1 bin/docker-test
# Records which routes (verb + controller#action) the specs exercised and prints
# any route in config/routes.rb that no spec hit.
if ENV['ROUTE_COVERAGE']
  module RouteCoverage
    HITS = Set.new

    def self.all_routes
      Rails.application.routes.routes.filter_map do |r|
        next if r.defaults[:controller].blank? || r.defaults[:controller].start_with?('rails/')

        verb = r.verb.presence || 'ANY'
        "#{verb} #{r.defaults[:controller]}##{r.defaults[:action]}"
      end.uniq
    end
  end

  ActiveSupport::Notifications.subscribe('process_action.action_controller') do |*, payload|
    controller = payload[:controller].underscore.delete_suffix('_controller')
    RouteCoverage::HITS << "#{payload[:method]} #{controller}##{payload[:action]}"
  end

  RSpec.configure do |config|
    config.after(:suite) do
      missing = RouteCoverage.all_routes.reject do |route|
        verb, target = route.split(' ', 2)
        verbs = verb.split('|')
        verbs.any? { |v| RouteCoverage::HITS.include?("#{v} #{target}") } ||
          (verbs.include?('PATCH') && RouteCoverage::HITS.include?("PUT #{target}")) ||
          (verbs.include?('PUT') && RouteCoverage::HITS.include?("PATCH #{target}"))
      end
      total = RouteCoverage.all_routes.size
      puts "\nRoute coverage: #{total - missing.size}/#{total}"
      puts(missing.map { |m| "  not exercised: #{m}" })
    end
  end
end
# rubocop:enable RSpec/Output, Metrics/AbcSize
