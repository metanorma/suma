# frozen_string_literal: true

require "pathname"

module Suma
  # Seals Pathname for worker Ractors on Ruby 3.3–3.4.
  #
  # Pathname#relative_path_from compares path components through the
  # constant Pathname::SAME_PATHS, a Proc defined at the top level of
  # pathname.rb (so its self is the main object, which no Ractor can
  # share), and a worker may not read an unshareable constant: every API
  # that computes a relative path raised there (metanorma/suma#320).
  # Ruby 4.0 replaced the comparison. The seal swaps the Proc for a
  # shareable one with the same body; the answers are unchanged.
  module PathnameSeal
    class << self
      def seal!
        return true if @sealed
        return true unless defined?(::Pathname::SAME_PATHS)

        quietly do
          ::Pathname.const_set(:SAME_PATHS, RactorSupport.shareable(same_paths))
        end
        @sealed = true
      end

      private

      # The comparison pathname.rb makes: case-insensitive where the
      # file system is. #casecmp answers nil for incomparable encodings,
      # so the zero? form pathname.rb avoids is avoided here too.
      def same_paths
        if ::File::FNM_SYSCASE.nonzero?
          proc { |left, right| left.casecmp(right) == 0 } # rubocop:disable Style/NumericPredicate
        else
          proc { |left, right| left == right }
        end
      end

      # Ruby warns on reassigning a constant ($VERBOSE = nil quiets it).
      def quietly
        verbose = $VERBOSE
        $VERBOSE = nil
        yield
      ensure
        $VERBOSE = verbose
      end
    end
  end
end
