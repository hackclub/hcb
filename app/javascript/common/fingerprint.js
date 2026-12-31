import { UAParser } from 'ua-parser-js'
import FingerprintJS from '@fingerprintjs/fingerprintjs'

export default async function fingerprint() {
  const result = new UAParser().getResult()
  const fingerprint = await FingerprintJS.load().then(fp => fp.get())

  return {
    fingerprint: fingerprint.visitorId,
    device_info: result.browser.name + ' ' + result.browser.version,
    os_info: result.os.name + ' ' + result.os.version,
    timezone: fingerprint.components.timezone.value,
  }
}
