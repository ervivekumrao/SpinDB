# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

class Spindb < Formula
  desc "One-command local database container launcher and SQL Web Studio"
  homepage "https://github.com/ervivekumrao/SpinDB"
  url "https://github.com/ervivekumrao/SpinDB/archive/refs/heads/main.tar.gz"
  version "1.0.0"
  license "Apache-2.0"

  depends_on "bash"
  depends_on "python@3.12"

  def install
    libexec.install Dir["*"]
    bin.install_symlink libexec/"bin/spinctl"
  end

  test do
    assert_match "Usage:", shell_output("#{bin}/spinctl --help")
  end
end
