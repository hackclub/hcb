// Like Rails' number_to_human_size: "709 KB", "11.5 MB"
export function humanSize(bytes) {
  const units = ['Bytes', 'KB', 'MB', 'GB']
  let size = bytes
  let unit = 0
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024
    unit++
  }
  const rounded = unit === 0 ? size : Number(size.toPrecision(3))
  return `${rounded} ${units[unit]}`
}
