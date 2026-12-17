# frozen_string_literal: true

module ReceiptService
  # Squishling reads a receipt's file as it is (ReceiptService::Match passes the attachment): a PDF goes to the model
  # as a document, text as text. Images are the exception: this scales them down to JPEGs (and converts the formats a
  # model can't read, such as an iPhone's HEIC or a fax's TIFF), so a request stays small enough for Coolhand to
  # capture whole.
  module ReceiptImage

    MAX_EDGE = 1024

    # Whether a file Squishling read is a picture, however its format: an Image, or a Document of an image type that
    # no provider takes (HEIC, TIFF), which Squishling leaves for a sanitizer to convert.
    def self.picture?(file)
      file.is_a?(Squishling::Image) || (file.is_a?(Squishling::Document) && file.media_type.start_with?("image/"))
    end

    # A Squishling::Image of the file, at most MAX_EDGE on its longest side, as a JPEG.
    def self.scale(file)
      Tempfile.create(["receipt", ".img"], binmode: true) do |source|
        source.write(file.data)
        source.flush
        # The output gets its own block-scoped file: left to image_processing, it would be a Tempfile nobody closes
        # until the GC finalizer runs, one open descriptor per shadow run.
        Tempfile.create(["receipt", ".jpeg"], binmode: true) do |scaled|
          ImageProcessing::MiniMagick.source(source.path).loader(page: 0).resize_to_limit(MAX_EDGE, MAX_EDGE).convert("jpeg").call(destination: scaled.path)
          Squishling::Image.new(data: File.binread(scaled.path), media_type: "image/jpeg")
        end
      end
    end

  end

end
