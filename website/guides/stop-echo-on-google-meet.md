---
title: How to stop echo on Google Meet without headphones
description: Why people hear themselves when you take a call on your Mac's speakers, quick fixes that work in any browser, and how Browsa's own audio engine removes the echo.
answer: The echo people hear is their own voice, coming out of your speakers and back in through your microphone. Turning your speakers down helps in any browser. To fix it properly, you need a browser with good echo cancellation, and that's why we built an audio engine into Browsa.
date: 2026-12-22
order: 2
video: /media/whats-new/audio-engine.mp4
poster: /media/whats-new/audio-engine.webp
alt: A waveform of what the call hears: with Browsa Audio Engine switched on, the echo and background noise mostly drop away, leaving your voice.
---
## Quick fixes in any browser

If other people can hear themselves, the problem is at your end, even though your sound is fine. [Google's own advice](https://support.google.com/meet/answer/10620583?hl=en) covers the first three:

- Use headphones, so your microphone can't hear the call
- Turn your speakers down
- Mute yourself when you're not speaking
- Check that nobody else in the room has joined the same call with their sound on
- If you use an external speaker, move it away from your microphone

## Why some browsers echo more than others

Every call app has to take the sound of your speakers back out of your microphone. That's called echo cancellation, and in a video call on a web page the browser does it. So the same meeting, on the same Mac, can sound different depending on the browser you join from.

I've always found Chrome the best at this. In Safari, joining Meet on my Mac's own mic and speakers was unusable, because everyone else got a constant echo. I kept switching browsers just for meetings, and that's why we built our own.

## What Browsa does

Browsa Audio Engine cancels echo, cuts background noise and keeps your voice level. It works for any call in a tab, with nothing to install, and it's on by default.

- **Echo cancellation.** It uses WebRTC's AEC3 canceller, the open source one Chrome uses, and gives it an exact copy of the call's sound to compare with your microphone.
- **Clock alignment.** Microphones and speakers run on separate clocks that drift apart. The engine tracks both to within a few parts per million and corrects for it.
- **Join protection.** A canceller needs a moment to learn the room. Until it has, the engine holds any leak down by a further 30 dB, so the start of a call is clean too.
- **Speech-gated gain.** Your level comes up only while you're talking, so the room isn't amplified in the gaps.

## How we tested it

We built a [test bench](https://github.com/jmaorr/Browsa/tree/main/tools/audio-bench) that plays two voices through real speakers in a real room, one as the caller and one as you, and records what the caller would hear.

Echo is scored with the formula in G.131, the ITU's standard for echo on phone calls. A score of 14 or more is acceptable, and 8 or less is annoying. On audio from a real Meet call, using a MacBook's own microphone and speakers, our final tuning scored above 26. That's one call on one Mac, so your room may differ.

## Try it

1. [Download Browsa](/download/) for Mac.
2. Join your next Meet without headphones.
3. Ask someone on the call whether they can hear themselves.

You need a Mac with Apple silicon. On an Intel Mac, calls use Apple's standard audio. To compare the two yourself, switch the engine off in Settings › Media & Calls and open Browsa again.

## Questions

### Why can I hear an echo of my own voice?

Your voice is coming out of someone else's speakers and into their microphone. Ask people to mute one at a time. When the echo stops, you've found whose microphone it is.

### Does Browsa's audio engine work with Zoom and Teams?

It works for calls that run in a browser tab, including the web versions of other call services. It doesn't change the sound in separate apps, such as the Zoom app.

### Does any of my call audio leave my Mac?

Only to the call itself, as it would in any browser. The echo and noise processing happens on your Mac.
