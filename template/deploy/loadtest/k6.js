// Test tải. Chạy từ máy KHÁC VPS:
//   docker run --rm -i -e BASE_URL=https://staging.example.com -e PATHS=/,/bai-viet -e PROFILE=smoke grafana/k6 run - < k6.js
import http from 'k6/http'
import { check, sleep } from 'k6'

const base = __ENV.BASE_URL
if (!base) throw new Error('Thiếu BASE_URL')
const paths = (__ENV.PATHS || '/').split(',')
const peak = Number(__ENV.VUS || 50)

const profiles = {
  smoke: [{ duration: '30s', target: 2 }],
  load: [
    { duration: '1m', target: peak },
    { duration: '3m', target: peak },
    { duration: '30s', target: 0 },
  ],
  stress: [
    { duration: '2m', target: peak },
    { duration: '2m', target: peak * 2 },
    { duration: '2m', target: peak * 4 },
    { duration: '1m', target: 0 },
  ],
}

export const options = {
  stages: profiles[__ENV.PROFILE || 'smoke'],
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<800'],
  },
}

export default function () {
  const path = paths[Math.floor(Math.random() * paths.length)]
  const res = http.get(base + path, { tags: { name: path } })
  check(res, { 'status 2xx/3xx': (r) => r.status >= 200 && r.status < 400 })
  sleep(1)
}
