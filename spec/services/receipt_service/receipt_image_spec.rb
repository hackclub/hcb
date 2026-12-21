# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::ReceiptImage do
  let(:png) { Squishling::Image.new(data: File.binread(file_fixture("receipt.png"))) }

  let(:tiff_document) do
    source = ImageProcessing::MiniMagick.source(file_fixture("receipt.png").to_s).convert!("tiff")
    Squishling::Document.new(data: File.binread(source.path), media_type: "image/tiff")
  end

  def dimensions(image)
    MiniMagick::Image.read(image.data).dimensions
  end

  describe ".picture?" do
    it "is true for an image, and for a document of an image type no provider takes (a fax's TIFF, an iPhone's HEIC)" do
      expect(described_class.picture?(png)).to be(true)
      expect(described_class.picture?(tiff_document)).to be(true)
    end

    it "is false for a PDF, text, and anything else" do
      expect(described_class.picture?(Squishling::Document.new(data: "%PDF-1.4", media_type: "application/pdf"))).to be(false)
      expect(described_class.picture?("date,total")).to be(false)
      expect(described_class.picture?({ "a" => 1 })).to be(false)
    end
  end

  describe ".scale" do
    it "scales a photo larger than the limit down to a JPEG, keeping its proportions" do
      stub_const("ReceiptService::ReceiptImage::MAX_EDGE", 100) # the fixture is a little over 100px, so no need for a huge image
      width, height = dimensions(png)

      scaled = described_class.scale(png)

      expect(scaled).to be_a(Squishling::Image)
      expect(scaled.media_type).to eq("image/jpeg")
      expect(scaled.data).to start_with("\xFF\xD8".b)
      expect(dimensions(scaled).max).to eq(100)
      expect(dimensions(scaled)).to eq(width > height ? [100, (100.0 * height / width).round] : [(100.0 * width / height).round, 100])
    end

    it "doesn't enlarge a photo smaller than the limit" do
      expect(dimensions(described_class.scale(png))).to eq(dimensions(png))
    end

    it "converts a format no provider takes to a JPEG" do
      scaled = described_class.scale(tiff_document)

      expect(scaled).to be_a(Squishling::Image)
      expect(scaled.media_type).to eq("image/jpeg")
    end

    it "uses only the first page of a multi-page TIFF" do
      Tempfile.create(["receipt-spec", ".tiff"]) do |source|
        MiniMagick.convert do |command|
          command << "-size" << "90x120" << "xc:white"
          command << "-size" << "120x90" << "xc:black"
          command << source.path
        end

        document = Squishling::Document.new(data: File.binread(source.path), media_type: "image/tiff")
        expect(dimensions(described_class.scale(document))).to eq([90, 120])
      end
    end

    it "fails on a file ImageMagick can't read, so the shadow run is reported as failed" do
      broken = Squishling::Image.new(data: "\x89PNG\r\n\x1A\nnot really".b)

      expect { described_class.scale(broken) }.to raise_error(MiniMagick::Error)
    end
  end
end
