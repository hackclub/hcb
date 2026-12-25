import { UAParser } from 'ua-parser-js'
import FingerprintJS from '@fingerprintjs/fingerprintjs'

const describe = ({ name, version }) =>
  [name, version].filter(Boolean).join(' ')

export default async function fingerprint() {
  const result = new UAParser().getResult()
  const fingerprint = await FingerprintJS.load().then(fp => fp.get())

  return {
    fingerprint: fingerprint.visitorId,
    device_info: describe(result.browser),
    os_info: describe(result.os),
    timezone: fingerprint.components.timezone.value,
  }
}
