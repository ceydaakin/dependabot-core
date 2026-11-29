# typed: false
# frozen_string_literal: true

require "spec_helper"
require "dependabot/cargo/file_updater/lockfile_updater"
require "dependabot/cargo/file_updater/duplicate_package_merger"

RSpec.describe Dependabot::Cargo::FileUpdater::DuplicatePackageMerger do
  subject(:merged_content) do
    described_class.new(
      lockfile_content: lockfile_content,
      entry_regex: Dependabot::Cargo::FileUpdater::LockfileUpdater::LOCKFILE_ENTRY_REGEX
    ).merged_content
  end

  let(:git_source) { "git+ssh://git@github.com/org/helper?tag=v0.1.0" }

  def package(name, version, source: nil, dependencies: [])
    lines = [%([[package]]), %(name = "#{name}"), %(version = "#{version}")]
    lines << %(source = "#{source}") if source
    lines << "dependencies = [\n#{dependencies.map { |d| %( "#{d}",\n) }.join}]" if dependencies.any?
    "#{lines.join("\n")}\n"
  end

  def lockfile(*packages)
    registry = "registry+https://github.com/rust-lang/crates.io-index"
    leaves = [package("serde", "1.0.0", source: registry), package("url", "2.0.0", source: registry)]
    "version = 4\n\n#{(packages + leaves).join("\n")}"
  end

  context "without duplicate entries" do
    let(:lockfile_content) do
      lockfile(
        package("app", "0.1.0", dependencies: %w(serde url)),
        package("helper", "0.1.0", source: "#{git_source}#abc", dependencies: ["url"])
      )
    end

    it { is_expected.to eq(lockfile_content) }
  end

  context "when another version of the duplicated crate is locked" do
    let(:lockfile_content) do
      lockfile(
        package("app", "0.1.0", dependencies: ["helper 0.1.0 (#{git_source})", "helper 0.2.0"]),
        package("helper", "0.1.0", source: "#{git_source}#abc", dependencies: ["url"]),
        package("helper", "0.1.0", source: "#{git_source}#abc", dependencies: ["serde"]),
        package("helper", "0.2.0", source: "registry+https://github.com/rust-lang/crates.io-index")
      )
    end

    it "keeps the version in references and unions the dependencies" do
      expect(merged_content).to eq(
        lockfile(
          package("app", "0.1.0", dependencies: ["helper 0.1.0", "helper 0.2.0"]),
          package("helper", "0.1.0", source: "#{git_source}#abc", dependencies: %w(serde url)),
          package("helper", "0.2.0", source: "registry+https://github.com/rust-lang/crates.io-index")
        )
      )
    end
  end

  context "when a reference can't be matched to a single package" do
    let(:lockfile_content) do
      lockfile(
        package("app", "0.1.0", dependencies: ["missing"]),
        package("helper", "0.1.0", source: "#{git_source}#abc", dependencies: ["url"]),
        package("helper", "0.1.0", source: "#{git_source}#abc", dependencies: ["serde"])
      )
    end

    it { is_expected.to eq(lockfile_content) }
  end
end
