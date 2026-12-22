// Simulated a7 III on the PC: device description, JSON-RPC and live view stream.
// Usage: node tools/mock-camera.mjs [ip-of-this-pc]   (default 127.0.0.1)
import http from 'node:http'
import fs from 'node:fs'
import { fileURLToPath } from 'node:url'

const host = process.argv[2] ?? '127.0.0.1'
const dir = fileURLToPath(new URL('./frames/', import.meta.url))
const frames = fs.readdirSync(dir).sort().map(f => fs.readFileSync(dir + f))
const started = Date.now()

const state = { status: 'IDLE', iso: '400', shutter: '1/50', f: '2.8' }
const choices = {
  iso: ['AUTO', '100', '200', '400', '800', '1600', '3200', '6400'],
  shutter: ['1/200', '1/100', '1/50', '1/25'],
  f: ['1.8', '2.8', '4.0', '5.6', '8.0'],
}
const setters = { setIsoSpeedRate: 'iso', setShutterSpeed: 'shutter', setFNumber: 'f' }
const getters = { getAvailableIsoSpeedRate: 'iso', getAvailableShutterSpeed: 'shutter', getAvailableFNumber: 'f' }
const apis = ['getAvailableApiList', 'getEvent', 'startLiveview', 'stopLiveview', 'startMovieRec', 'stopMovieRec',
  'actTakePicture', 'actHalfPressShutter', 'cancelHalfPressShutter', 'setLiveviewFrameInfo',
  ...Object.keys(setters), ...Object.keys(getters)]
const liveviewURL = `http://${host}:60152/liveviewstream?%211234%21%2a%3a%2a%3aimage%2fjpeg%3a%2a%21%21%21%21%21`

let waiting = []
const event = () => [
  { type: 'availableApiList', names: apis }, { type: 'cameraStatus', cameraStatus: state.status }, null,
  { type: 'liveviewStatus', liveviewStatus: true }, null,
  [{ type: 'storageInformation', recordableTime: 87, numberOfRecordableImages: -1 }],
  { type: 'shootMode', currentShootMode: 'movie', shootModeCandidates: [] },
  { type: 'isoSpeedRate', currentIsoSpeedRate: state.iso, isoSpeedRateCandidates: choices.iso },
  { type: 'shutterSpeed', currentShutterSpeed: state.shutter, shutterSpeedCandidates: choices.shutter },
  { type: 'fNumber', currentFNumber: state.f, fNumberCandidates: choices.f },
  { type: 'batteryInfo', batteryInfo: [{ levelNumer: 3, levelDenom: 4 }] },
]
const changed = () => { waiting.splice(0).forEach(send => send(event())) }

function rpc({ method, params }, send, fail) {
  if (method === 'getAvailableApiList') return send([apis])
  if (method === 'getEvent') return params[0] ? waiting.push(send) : send(event())
  if (method === 'startLiveview') return send([liveviewURL])
  if (method === 'startMovieRec' || method === 'stopMovieRec') {
    state.status = method === 'startMovieRec' ? 'MovieRecording' : 'IDLE'
    send([0]); return changed()
  }
  if (setters[method]) {
    const key = setters[method]
    if (!choices[key].includes(params[0])) return fail(3, 'Illegal Argument')
    state[key] = params[0]
    send([0]); return changed()
  }
  if (getters[method]) return send([state[getters[method]], choices[getters[method]]])
  if (apis.includes(method)) return send([0])
  fail(12, 'No Such Method')
}

function packet(type, seq, payload, frameInfo) {
  const padding = (4 - payload.length % 4) % 4
  const h = Buffer.alloc(136)
  h[0] = 0xFF
  h[1] = type
  h.writeUInt16BE(seq & 0xFFFF, 2)
  h.writeUInt32BE((Date.now() - started) >>> 0, 4)
  h.writeUInt32BE(0x24356879, 8)
  h.writeUIntBE(payload.length, 12, 3)
  h[15] = padding
  if (frameInfo) { h.writeUInt16BE(0x0100, 16); h.writeUInt16BE(1, 18); h.writeUInt16BE(16, 20) }
  return Buffer.concat([h, payload, Buffer.alloc(padding)])
}
const focus = Buffer.alloc(16)
;[4000, 3500, 6000, 6500].forEach((v, i) => focus.writeUInt16BE(v, i * 2))
focus[8] = 1

http.createServer((req, res) => {
  if (req.url !== '/DmsRmtDesc.xml') return res.writeHead(404).end()
  res.setHeader('Content-Type', 'text/xml')
  res.end(`<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0" xmlns:av="urn:schemas-sony-com:av"><device>
<friendlyName>ILCE-7M3 (simulator)</friendlyName><av:X_ScalarWebAPI_DeviceInfo>
<av:X_ScalarWebAPI_ServiceList><av:X_ScalarWebAPI_Service>
<av:X_ScalarWebAPI_ServiceType>camera</av:X_ScalarWebAPI_ServiceType>
<av:X_ScalarWebAPI_ActionList_URL>http://${host}:10000/sony</av:X_ScalarWebAPI_ActionList_URL>
</av:X_ScalarWebAPI_Service></av:X_ScalarWebAPI_ServiceList>
<av:X_ScalarWebAPI_ImagingDevice><av:X_ScalarWebAPI_LiveView_URL>
${liveviewURL}
</av:X_ScalarWebAPI_LiveView_URL></av:X_ScalarWebAPI_ImagingDevice>
</av:X_ScalarWebAPI_DeviceInfo></device></root>`)
}).listen(64321)

http.createServer((req, res) => {
  let body = ''
  req.on('data', d => body += d).on('end', () => {
    let q
    try { q = JSON.parse(body) } catch { return res.writeHead(400).end() }
    const reply = o => { res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify({ ...o, id: q.id })) }
    if (q.method !== 'getEvent') console.log(q.method, JSON.stringify(q.params))
    rpc(q, result => reply({ result }), (code, message) => reply({ error: [code, message] }))
  })
}).listen(10000)

http.createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': 'application/octet-stream' })
  res.socket.setNoDelay(true)
  let n = 0
  const timer = setInterval(() => {
    // Like a real camera: skip frames when the receiver cannot keep up.
    if (res.writableNeedDrain) return
    res.write(packet(1, n, frames[n % frames.length]))
    if (n % 5 === 0) res.write(packet(2, n, focus, true))
    n++
  }, 1000 / 15)
  res.on('close', () => clearInterval(timer))
}).listen(60152, () => console.log(`Simulated a7 III ready. Type this address in the app: ${host}`))
