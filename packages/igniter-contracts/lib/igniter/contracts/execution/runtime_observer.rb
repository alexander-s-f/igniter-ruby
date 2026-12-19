# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # One scope per inline invocation. Never put the listener on a cached
      # graph or hand it a callable, a candidate value or an exception.
      class RuntimeObserver
        def self.wrap(listener)
          return listener if listener.nil? || listener.is_a?(self)
          raise ArgumentError, "observer: must respond to call" unless listener.respond_to?(:call)

          new(listener, [])
        end

        def initialize(listener, path)
          @listener = listener
          @path = path.freeze
        end

        def child(name)
          self.class.new(@listener, @path + [name])
        end

        def started(node)
          emit(node, :started)
        end

        def completed(node, returned:, origin: nil, reads: nil)
          details = {}
          details[:decision] = returned ? :return : :pass if node.kind == :finish
          details[:origin] = origin if node.kind == :fact
          details[:reads] = reads if reads
          emit(node, :completed, **details)
        end

        def failed(node, error, reads: nil)
          details = { failure: error.is_a?(Types::AdmissionError) ? :admission : :execution }
          details[:reads] = reads if reads
          emit(node, :failed, **details)
        end

        private

        def emit(node, status, **details)
          event = { node: node.name, kind: node.kind, path: (@path + [node.name]).freeze, status: status, **details }
          @listener.call(event.freeze)
        rescue StandardError
          # A broken diagnostic sink must not stop work or mask a business failure.
          nil
        end
      end
    end
  end
end
