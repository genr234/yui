require "zlib"

# A ZIP archive with every file stored (no compression), which is all a
# Wallet .pkpass needs. `files` is { "name" => bytes } in archive order.
module StoredZip
  DOS_DATE = 0x21 # 1980-01-01, so the same files always zip to the same bytes

  def self.build(files)
    out = "".b
    central = "".b
    files.each do |name, data|
      name = name.to_s.b
      data = data.to_s.b
      crc = Zlib.crc32(data)
      offset = out.bytesize
      out << [ 0x04034b50, 20, 0, 0, 0, DOS_DATE, crc, data.bytesize, data.bytesize, name.bytesize, 0 ].pack("VvvvvvVVVvv")
      out << name << data
      central << [ 0x02014b50, 20, 20, 0, 0, 0, DOS_DATE, crc, data.bytesize, data.bytesize, name.bytesize, 0, 0, 0, 0, 0, offset ].pack("VvvvvvvVVVvvvvvVV")
      central << name
    end
    directory = out.bytesize
    out << central
    out << [ 0x06054b50, 0, 0, files.size, files.size, central.bytesize, directory, 0 ].pack("VvvvvVVv")
  end
end
