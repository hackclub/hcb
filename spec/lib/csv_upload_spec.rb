# frozen_string_literal: true

require "rails_helper"

RSpec.describe CsvUpload do
  def rows(content)
    described_class.new(StringIO.new(content), required_headers: %w[name backup_email]).rows
  end

  def errors(content)
    rows(content)
    []
  rescue CsvUpload::InvalidError => e
    e.errors
  end

  it "keys stripped values by normalized header" do
    expect(rows("\uFEFFName, Backup-Email \n Jane ,jane@example.org\n")).to eq([[{ "name" => "Jane", "backup_email" => "jane@example.org" }, 2]])
  end

  it "skips blank rows without losing count of the line numbers" do
    content = "\nname,backup_email\n\nJane,jane@example.org\n,\nJohn,\n"

    expect(rows(content)).to eq([
                                  [{ "name" => "Jane", "backup_email" => "jane@example.org" }, 4],
                                  [{ "name" => "John", "backup_email" => nil }, 6],
                                ])
  end

  it "explains what's wrong with a file it can't read" do
    expect(errors("")).to eq(["CSV file is empty or has no headers"])
    expect(errors("name\nJane")).to eq(["Missing required headers: backup_email"])
    expect(errors("name,backup_email\n")).to eq(["CSV file has no data rows"])
    expect(errors("name,backup_email\n\"Jane")).to contain_exactly(start_with("Invalid CSV format"))
    expect(errors("name,backup_email\n\xFF\xFE,x")).to eq(["Invalid file: please upload a valid UTF-8 encoded CSV file"])
    expect(errors("name,backup_email\n#{"\n" * 1.megabyte}")).to eq(["File is too large. Maximum size is 1 MB."])
  end

  describe ".validate!" do
    it "does nothing without errors" do
      expect { described_class.validate!([]) }.not_to raise_error
    end

    it "keeps only the first few errors" do
      expect { described_class.validate!((1..12).map(&:to_s)) }.to raise_error(CsvUpload::InvalidError) { |error|
        expect(error.errors).to eq([*("1".."10"), "...and 2 more errors"])
      }
    end
  end
end
