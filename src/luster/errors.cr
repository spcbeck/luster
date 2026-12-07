module Luster
  # Base error class for all luster library and CLI errors.
  class Error < Exception
  end

  # Raised when an image file or stream cannot be parsed or encoded.
  class FormatError < Error
  end

  # Raised when input parameters, manifests, or validation rules fail.
  class ValidationError < Error
  end

  # Raised when strict mode rejects mismatched input image dimensions.
  class DimensionMismatchError < Error
  end
end
