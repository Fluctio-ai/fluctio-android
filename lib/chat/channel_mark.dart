import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';

/// Per-channel brand marks, ported from the web ChannelIcon asset map
/// (channel-icon.tsx:4). Sources live in web/public/channels — the svgs
/// rasterized to transparent PNGs (long edge ~256) plus the two png
/// originals — so the app carries no svg-renderer dependency for seven
/// small marks.
const _channelAssets = <String, String>{
  'telegram': 'assets/channels/telegram.png',
  'discord': 'assets/channels/discord.png',
  'slack': 'assets/channels/slack.png',
  'line': 'assets/channels/line.png',
  'feishu': 'assets/channels/feishu.png',
  'wechat': 'assets/channels/wechat.png',
  'qq': 'assets/channels/qq.png',
};

/// Half-clipped brand-mark watermark for IM-sourced user bubbles — web
/// parity (chat-screen.tsx, web 2ba2ddd): a 24px mark anchored past the
/// bubble's bottom-right corner, rotated -12° at 50% opacity; the bubble
/// itself clips the overhang (the _UserBubble Container's clipBehavior
/// plays overflow-hidden). A long-press tooltip carries the channel name
/// the old text label used to show — the web keeps it as the hover
/// title; touch has no hover. Returns null when the channel has no
/// brand mark (the web ChannelIcon null contract: heartbeat, web and
/// unknown plugin channels stay bare).
///
/// [padX]/[padY] are the bubble Container's horizontal/vertical padding
/// — Positioned anchors to the Stack's content box (inside the padding),
/// so the offsets must overshoot by the padding to poke past the visible
/// bubble edge like the web's negative corner offsets do.
///
/// Must land as a direct child of a Stack (it is a Positioned).
Positioned? channelWatermark(String? channel, {double padX = 0, double padY = 0}) {
  if (channel == null) return null;
  final src = _channelAssets[channel];
  if (src == null) return null;
  return Positioned(
    right: -(padX + 6), // web: -right-1.5, from the bubble's edge
    bottom: -(padY + 8), // web: -bottom-2, from the bubble's edge
    child: Tooltip(
      message: channelLabel(channel),
      child: Transform.rotate(
        angle: -12 * math.pi / 180,
        child: Opacity(
          opacity: 0.5, // web: opacity-50
          child: Image.asset(
            src,
            width: 24, // web: size-6 — fixed, it artwork-scaled, not text
            height: 24,
            // object-contain parity — letterboxes WeChat's 50×40 art.
            fit: BoxFit.contain,
          ),
        ),
      ),
    ),
  );
}
