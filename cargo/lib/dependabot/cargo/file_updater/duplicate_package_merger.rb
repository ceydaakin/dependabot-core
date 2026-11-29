# typed: strict
# frozen_string_literal: true

require "sorbet-runtime"
require "toml-rb"

module Dependabot
  module Cargo
    class FileUpdater
      # Merges `[[package]]` entries that share a name, version and source.
      #
      # Cargo never writes such entries, but the SSH -> HTTPS swap in
      # LockfileUpdater can create them: a git crate required by SSH URL from
      # inside another git crate is resolved under both the swapped HTTPS URL
      # and the original SSH URL, and swapping back gives both entries the same
      # identity (#17058). Cargo unifies features per package, so the merged
      # entry depends on the union of both dependency lists. References to a
      # merged package are re-encoded the way Cargo encodes them: name only when
      # the name is unique, then "name version", then "name version (source)".
      class DuplicatePackageMerger
        extend T::Sig

        PackageKey = T.type_alias { [String, T.nilable(String), T.nilable(String)] }

        class Entry < T::Struct
          const :text, String
          const :key, PackageKey
          const :references, T::Array[String]
        end

        sig { params(lockfile_content: String, entry_regex: Regexp).void }
        def initialize(lockfile_content:, entry_regex:)
          @lockfile_content = lockfile_content
          @entry_regex = entry_regex
        end

        sig { returns(String) }
        def merged_content
          entries = parsed_entries
          keys = entries.map(&:key)
          duplicated = keys.select { |key| keys.count(key) > 1 }.uniq
          return lockfile_content if duplicated.empty?

          dependencies = merged_dependencies(entries, keys.uniq)
          return lockfile_content unless dependencies

          rewrite_entries(entries, dependencies, duplicated, keys.uniq)
        end

        private

        sig { returns(String) }
        attr_reader :lockfile_content

        sig { returns(Regexp) }
        attr_reader :entry_regex

        sig { returns(T::Array[Entry]) }
        def parsed_entries
          lockfile_content.to_enum(:scan, entry_regex).map do
            text = T.must(Regexp.last_match).to_s
            package = T.cast(TomlRB.parse(text).fetch("package"), T::Array[T::Hash[String, T.anything]]).first
            Entry.new(
              text: text,
              key: [
                T.cast(T.must(package).fetch("name"), String),
                T.cast(T.must(package)["version"], T.nilable(String)),
                T.cast(T.must(package)["source"], T.nilable(String))
              ],
              references: T.cast(T.must(package).fetch("dependencies", []), T::Array[String])
            )
          end
        end

        # Maps each package to its dependencies (key => reference as written).
        # Returns nil when a reference can't be matched to exactly one package,
        # so an unexpected lockfile is left as Cargo wrote it.
        sig do
          params(entries: T::Array[Entry], keys: T::Array[PackageKey])
            .returns(T.nilable(T::Hash[PackageKey, T::Hash[PackageKey, String]]))
        end
        def merged_dependencies(entries, keys)
          merged = T.let({}, T::Hash[PackageKey, T::Hash[PackageKey, String]])
          entries.each do |entry|
            dependencies = merged[entry.key] ||= {}
            entry.references.each do |reference|
              dependency_key = resolve_reference(reference, keys)
              return nil unless dependency_key

              dependencies[dependency_key] ||= reference
            end
          end
          merged
        end

        sig { params(reference: String, keys: T::Array[PackageKey]).returns(T.nilable(PackageKey)) }
        def resolve_reference(reference, keys)
          name, version, source = parse_reference(reference)
          candidates = keys.select do |key_name, key_version, key_source|
            key_name == name &&
              (version.nil? || key_version == version) &&
              (source.nil? || without_precise(key_source) == source)
          end
          candidates.one? ? candidates.first : nil
        end

        # A reference is "name", "name version" or "name version (source)".
        sig { params(reference: String).returns([String, T.nilable(String), T.nilable(String)]) }
        def parse_reference(reference)
          name, version, source = reference.split(" ", 3)
          source = source.delete_prefix("(").delete_suffix(")") if source
          [T.must(name), version, source]
        end

        sig { params(source: T.nilable(String)).returns(T.nilable(String)) }
        def without_precise(source)
          source&.split("#", 2)&.first
        end

        # Mirrors Cargo's EncodablePackageId: the parts a reference needs.
        sig { params(key: PackageKey, keys: T::Array[PackageKey]).returns(String) }
        def encode_reference(key, keys)
          name, version, source = key
          long_form = "#{name} #{version} (#{without_precise(source)})"
          # V1 lockfiles (checksums under [metadata]) always use the long form.
          return long_form if lockfile_content.include?("\n[metadata]")

          same_name = keys.select { |other| other[0] == name }
          return name if same_name.one?
          return "#{name} #{version}" if same_name.one? { |other| other[1] == version }

          long_form
        end

        sig do
          params(
            entries: T::Array[Entry],
            dependencies: T::Hash[PackageKey, T::Hash[PackageKey, String]],
            duplicated: T::Array[PackageKey],
            keys: T::Array[PackageKey]
          ).returns(String)
        end
        def rewrite_entries(entries, dependencies, duplicated, keys)
          content = lockfile_content
          kept = T.let([], T::Array[PackageKey])
          entries.each do |entry|
            replacement = ""
            unless kept.include?(entry.key)
              kept << entry.key
              references = T.must(dependencies[entry.key]).map do |dependency_key, reference|
                duplicated.include?(dependency_key) ? encode_reference(dependency_key, keys) : reference
              end
              next if references == entry.references

              replacement = with_dependencies(entry.text, sorted(references))
            end
            content = content.sub(entry.text) { replacement }
          end
          content
        end

        # Cargo sorts the encoded ids; a missing part sorts first, as Rust's None does.
        sig { params(references: T::Array[String]).returns(T::Array[String]) }
        def sorted(references)
          references.uniq.sort_by { |reference| parse_reference(reference).compact }
        end

        sig { params(entry: String, references: T::Array[String]).returns(String) }
        def with_dependencies(entry, references)
          list = references.map { |reference| " \"#{reference}\",\n" }.join
          start = entry.index("dependencies = [\n")
          if start.nil?
            body = entry.rstrip
            return "#{body}\ndependencies = [\n#{list}]#{entry.delete_prefix(body)}"
          end

          finish = T.must(entry.index("]", start))
          "#{entry[0...start]}dependencies = [\n#{list}#{entry[finish..]}"
        end
      end
    end
  end
end
