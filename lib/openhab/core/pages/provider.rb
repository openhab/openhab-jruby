# frozen_string_literal: true

require_relative "../ui/provider"

module OpenHAB
  module Core
    # MainUI page definitions.
    module Pages
      # Supplies Ruby pages to MainUI until the script is unloaded.
      class Provider < UI::Provider
        # @!visibility private
        def self.namespace
          "ui:page"
        end

        # @!visibility private
        def check_ownership(uid, update:, registry: self.class.registry)
          registry.synchronized do
            existing = registry.get(uid)
            next unless existing

            unless registry.get_provider(existing) == self
              raise ArgumentError, "Page #{uid} is owned by another provider"
            end
            raise ArgumentError, "Page #{uid} already exists" unless update

            existing
          end
        end

        # @!visibility private
        def store(page, update:)
          registry = self.class.registry
          uid = page.uid
          # The Java registry monitor is shared across script providers and JRuby runtimes.
          registry.synchronized do
            existing = check_ownership(uid, update:, registry:)
            begin
              existing ? self.update(page) : add(page)
            ensure
              registered = registry.get(uid).equal?(page)
              # OpenHAB can reject an addition without raising. Restore the local entry without a registry event.
              unless registered
                @elements.compute(uid) { |_key, current| current.equal?(page) ? existing : current }
              end
            end
            raise ArgumentError, "MainUI registry rejected page #{uid}" unless registered

            page
          end
        end

        # @!visibility private
        def remove(uid)
          self.class.registry.synchronized { super }
        end
      end
    end
  end
end
