import React, { useEffect, useRef } from 'react';
import { AccessibilityInfo, Animated, View } from 'react-native';
import Svg, { G, Path } from 'react-native-svg';

// The counters and serifs are drawn together so they scale on both platforms.
const letters = [
  'M2 4H23C40 4 51 15 51 31S40 58 23 58H2V57.5C8 57.4 9 56 9 52V10C9 6 8 4.6 2 4.5Z M13 4.6V57.4H23C38 57.4 46 47 46 31S38 4.6 23 4.6Z',
  'M78 35C72 39 58 39 58 51C58 56 61 58 64 58C69 58 74 54 78 48Z M78 49C74 55 69 59 63 59C57 59 54 56 54 51C54 40 71 39 78 34.4V31C78 25 75 23 70 23C63 23 60 27 59 31C58.6 33 55 33 56 30C57 26 64 22.4 70 22.4C77 22.4 81 26 81 32V52C81 59 84 58 87 54L87.4 54.4C83 61 78 60 78 53Z',
  'M87 26V25.6L95 22.5V32C97 26 101 22.5 106 22.5C110 22.5 112 25 111 27.3C110 29 108.7 28.2 108 26.8C105 21 97 25 95 34V53C95 57 96 57.4 101 57.6V58H87V57.6C91 57.4 92 56.7 92 53V30C92 26 91 25 87 26Z',
  'M113 26V25.6L121 22.5V53C121 57 122 57.4 126 57.6V58H113V57.6C117 57.4 118 57 118 53V30C118 26 117 25 113 26Z',
  'M159 49C156 56 151 59 145 59C134 59 128 51 128 41C128 30 136 22.4 146 22.4C154 22.4 159 27 158 31C157.6 33 155 32.7 154.6 30.8C154 26 151 23 146 23C138 23 131.5 30 131.5 41C131.5 51 137 58 145 58C151 58 156 54 158.5 48.8Z',
  'M164 37H191C191 28 185 22.4 177 22.4C167 22.4 161 30 161 41C161 51 167 59 178 59C185 59 189 55 192 48L191.5 47.8C189 54 184 58 178 58C169 58 164 50 164 40Z M164.1 36.4C165 28 170 23 177 23C183 23 187 28 187 36.4Z',
  'M193 23H199V17C199 7 203 2 211 2C216 2 220 5 219 8C218.5 9.6 216.5 9.3 216 7.5C215.3 4 214 2.6 211 2.6C205 2.6 202 7 202 16V23H211V23.7H202V53C202 57 203 57.4 209 57.5V58H193V57.5C198 57.4 199 57 199 53V23.7H193Z',
  'M213 23H226V23.5C222 23.5 221 24.5 222 27L234 53L244 28C245 25 244 23.5 240 23.5V23H251V23.5C248 23.5 246 25 244.8 28L229 67C226 74 222 79 216 79C211 79 208 76 209 74C210 72 211.5 73 212.5 75C216 81 224 77 228 67L231.8 57.6L218 27C217 24.5 216 23.5 213 23.5Z',
];

const sparkle = 'M119.5 8C120.1 11 120.5 11.4 123.5 12C120.5 12.6 120.1 13 119.5 16C118.9 13 118.5 12.6 115.5 12C118.5 11.4 118.9 11 119.5 8Z';

export default function DaricefyWordmark({
  width = 108, color = '#F5F8F7', accent = '#00B47C', shimmer = false,
}: { width?: number; color?: string; accent?: string; shimmer?: boolean }) {
  const glow = useRef(new Animated.Value(0)).current;
  useEffect(() => {
    if (!shimmer) return;
    let active = true;
    const animation = Animated.sequence([
      Animated.delay(520),
      Animated.timing(glow, { toValue: 1, duration: 210, useNativeDriver: true }),
      Animated.timing(glow, { toValue: 0, duration: 450, useNativeDriver: true }),
    ]);
    AccessibilityInfo.isReduceMotionEnabled().then(reduced => {
      if (active && !reduced) animation.start();
    }).catch(() => {});
    return () => { active = false; animation.stop(); };
  }, [glow, shimmer]);

  // Slightly reinforce the fine strokes in compact navigation bars.
  const stroke = width < 130 ? 1.35 : width < 200 ? 0.7 : 0.4;
  return (
    <View accessible accessibilityRole="image" accessibilityLabel="Daricefy"
      style={{ width, maxWidth: '100%', aspectRatio: 254 / 81, flexShrink: 1 }}>
      <Svg width="100%" height="100%" viewBox="0 0 254 81">
        <G fill={color} stroke={color} strokeWidth={stroke} strokeLinejoin="round">
          {letters.map((d, index) => <Path key={index} d={d} fillRule="evenodd" />)}
        </G>
        <Path d={sparkle} fill={accent} stroke={accent} strokeWidth={stroke} strokeLinejoin="round" />
      </Svg>
      {shimmer && (
        <Animated.View pointerEvents="none" style={{
          position: 'absolute', left: '43.9%', top: '4.94%', width: '6.3%', aspectRatio: 1,
          opacity: glow, transform: [{ scale: glow.interpolate({ inputRange: [0, 1], outputRange: [0.5, 1] }) }],
        }}>
          <Svg width="100%" height="100%" viewBox="0 0 16 16">
            <Path fill="#78FFD1" d="M8 0Q8 8 16 8Q8 8 8 16Q8 8 0 8Q8 8 8 0Z" />
          </Svg>
        </Animated.View>
      )}
    </View>
  );
}
