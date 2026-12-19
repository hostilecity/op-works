# Sizes in words (P5-SIZES): a change over the window, as the PostgreSQL tab shows it. The Sizes card went with its
# chart: filesystems are on Disks (VOLUME-DISKS) and databases on the PostgreSQL tab.
module SizesChartHelper
  def size_change(bytes) = bytes.zero? ? "No change" : "#{bytes.negative? ? '−' : '+'}#{number_to_human_size(bytes.abs)}"
end
