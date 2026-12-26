const state = document.getElementById("state")
const controls = document.getElementById("controls")
const muteButton = document.getElementById("mute")
const leaveButton = document.getElementById("leave")
const others = document.getElementById("others")
const wait = seconds => new Promise(done => setTimeout(done, seconds * 1000))
const log = (event, more = {}) =>
  fetch("/made-up/log", { method: "POST", body: JSON.stringify({ at: Date.now() / 1000, event, ...more }) }).catch(() => {})

let microphone, near, far, context, over = false, go = false

async function connect(setup) {
  context = new AudioContext()
  await context.resume()
  const voice = context.createMediaStreamDestination()
  near = new RTCPeerConnection()
  far = new RTCPeerConnection()
  near.onicecandidate = event => far.addIceCandidate(event.candidate)
  far.onicecandidate = event => near.addIceCandidate(event.candidate)
  near.ontrack = event => {
    others.srcObject = new MediaStream([event.track])
    others.play().then(() => log("others play"), error => log("others blocked", { error: String(error) }))
  }
  for (const track of microphone?.getTracks() ?? []) near.addTrack(track, microphone)
  if (!microphone) near.addTransceiver("audio", { direction: "recvonly" })
  await near.setLocalDescription(await near.createOffer())
  await far.setRemoteDescription(near.localDescription)
  for (const track of voice.stream.getTracks()) far.addTrack(track, voice.stream)
  await far.setLocalDescription(await far.createAnswer())
  await near.setRemoteDescription(far.localDescription)
  for (let tries = 0; near.connectionState !== "connected" && tries < 100; tries++) await wait(0.1)
  log("connection", { state: near.connectionState, context: context.state })
  return voice
}

async function openMicrophone() {
  try {
    microphone = await navigator.mediaDevices.getUserMedia({ audio: true })
    log("microphone", { label: microphone.getAudioTracks()[0].label })
  } catch (error) {
    log("microphone failed", { error: String(error) })
  }
}

async function speak(piece, voice) {
  if (piece.side !== "others") {
    const read = document.getElementById("read")
    if (piece.text) read.textContent = `Please read aloud now: ${piece.text}`
    log("silence", { id: piece.id })
    await wait(piece.seconds)
    read.textContent = ""
    return
  }
  const reply = await fetch(`/made-up/voice/${piece.id}.wav`)
  const sound = await context.decodeAudioData(await reply.arrayBuffer())
  const player = context.createBufferSource()
  player.buffer = sound
  player.connect(voice)
  if (over) return
  log("say", { id: piece.id, seconds: sound.duration })
  await new Promise(done => {
    player.onended = done
    player.start()
  })
  for (const one of (await near.getStats()).values()) {
    if (one.type === "inbound-rtp" && one.kind === "audio") log("arrived", { id: piece.id, energy: one.totalAudioEnergy ?? null, seconds: one.totalSamplesDuration ?? null })
  }
}

function leave() {
  if (over) return
  over = true
  log("hung up")
  others.pause()
  others.srcObject = null
  microphone?.getTracks().forEach(track => track.stop())
  near?.close()
  far?.close()
  context?.close()
  controls.remove()
  document.title = "Meeting ended"
  state.textContent = "You left the meeting"
}

const orders = {
  go: () => { go = true },
  mute: () => { microphone.getAudioTracks()[0].enabled = false },
  unmute: () => { microphone.getAudioTracks()[0].enabled = true },
  release: () => microphone.getTracks().forEach(track => track.stop()),
  open: openMicrophone,
  leave,
}

async function stillPlaying() {
  while (!over) {
    const now = { time: others.currentTime, paused: others.paused, context: context?.state ?? null }
    for (const one of (await near.getStats()).values()) {
      if (one.type === "inbound-rtp" && one.kind === "audio") now.energy = one.totalAudioEnergy ?? null
      if (one.type === "media-playout") now.played = one.totalSamplesDuration ?? null
    }
    if (!over) log("playing", now)
    await wait(1)
  }
}

async function listen() {
  while (!over) {
    const next = await fetch("/made-up/next", { cache: "no-store" }).then(reply => reply.json()).catch(() => [])
    for (const order of next) {
      try {
        await orders[order]()
        log("did", { order })
      } catch (error) {
        log("order failed", { order, error: String(error) })
      }
    }
    await wait(0.4)
  }
}

async function start() {
  const setup = await (await fetch("/made-up/setup.json", { cache: "no-store" })).json()
  document.title = setup.title
  if (setup.microphone) document.getElementById("asks").textContent = "If macOS asks whether Google Chrome may use the microphone, click Allow. Near the end, read the four sentences aloud when they appear here. If anything else asks something, don't click. Tell the agent."
  if (setup.microphone && !setup.startsMuted) await openMicrophone()
  listen().catch(error => log("page failed", { error: String(error) }))
  if (setup.kind === "lobby") {
    state.textContent = "Please wait. The host will let you in soon."
    if (setup.connectsEarly) await connect(setup)
    log("waiting")
    return
  }
  const voice = await connect(setup)
  leaveButton.textContent = setup.leave
  leaveButton.setAttribute("aria-label", setup.leave)
  controls.hidden = false
  state.textContent = "In the meeting"
  log("joined")
  const joined = Date.now()
  stillPlaying().catch(error => log("playing unknown", { error: String(error) }))
  for (let round = 0; !go && !over && Date.now() - joined < setup.openerFor * 1000; round++) {
    await speak({ id: setup.openers[round % setup.openers.length], side: "others" }, voice)
    await wait(setup.openerPause ?? 1)
  }
  await wait(setup.quietAtStart)
  for (const piece of setup.pieces) {
    if (over) return
    await speak(piece, voice).catch(error => log("piece failed", { id: piece.id, error: String(error) }))
    await wait(setup.pause)
  }
  if (over) return
  log("all said")
  await wait(setup.quietAtEnd)
  if (setup.leavesByItself) leave()
}

leaveButton.onclick = leave
muteButton.onclick = () => {
  const track = microphone?.getAudioTracks()[0]
  if (!track) return
  track.enabled = !track.enabled
  muteButton.textContent = track.enabled ? "Mute" : "Unmute"
  muteButton.setAttribute("aria-label", muteButton.textContent)
  log(track.enabled ? "unmuted" : "muted")
}
start().catch(error => log("page failed", { error: String(error) }))
