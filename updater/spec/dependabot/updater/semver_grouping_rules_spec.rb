# typed: false
# frozen_string_literal: true

require "spec_helper"
require "dependabot/dependency"
require "dependabot/dependency_group"
require "dependabot/job"
require "dependabot/update_checkers/base"
require "dependabot/updater/semver_grouping_rules"
require "support/dummy_package_manager/dummy"

RSpec.describe Dependabot::Updater::SemverGroupingRules do
  subject(:rules) { described_class.new(job: job) }

  let(:job) { instance_double(Dependabot::Job, package_manager: "dummy") }
  let(:group) do
    Dependabot::DependencyGroup.new(
      name: "minor-patch",
      rules: { "patterns" => ["*"], "update-types" => update_types }
    )
  end
  let(:update_types) { %w(minor patch) }
  let(:dependency) do
    Dependabot::Dependency.new(
      name: "types-networkx",
      version: current_version,
      requirements: [],
      package_manager: "dummy"
    )
  end
  let(:checker) { instance_double(Dependabot::UpdateCheckers::Base, latest_version: latest_version) }

  def allow_grouping?
    rules.allow_grouping?(group, dependency, checker) { :own }
  end

  describe "#allow_grouping?" do
    context "when the update is a patch update" do
      let(:current_version) { "3.6.1" }
      let(:latest_version) { "3.6.2" }

      it { expect(allow_grouping?).to be(true) }
    end

    context "when the update is a major update" do
      let(:current_version) { "3.6.1" }
      let(:latest_version) { "4.0.0" }

      it { expect(allow_grouping?).to be(false) }
    end

    context "when only the fourth version segment changes" do
      let(:current_version) { "3.6.1.20261024" }
      let(:latest_version) { "3.6.1.20261122" }

      it "treats the update as a patch update" do
        expect(allow_grouping?).to be(true)
      end

      context "when the group does not accept patch updates" do
        let(:update_types) { %w(minor) }

        it { expect(allow_grouping?).to be(false) }
      end
    end

    context "when the latest version is lower than the current version" do
      let(:current_version) { "3.6.1.20261122" }
      let(:latest_version) { "3.6.1.20261024" }

      it { expect(allow_grouping?).to be(false) }
    end
  end
end
