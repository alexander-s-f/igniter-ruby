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

        def completed(node, returned:, origin: nil)
          if node.kind == :finish
            emit(node, :completed, decision: returned ? :return : :pass)
          elsif node.kind == :fact
            emit(node, :completed, origin: origin)
          else
            emit(node, :completed)
          end
        end

        def failed(node, error)
          emit(node, :failed, failure: error.is_a?(Types::AdmissionError) ? :admission : :execution)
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
