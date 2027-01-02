import React, { forwardRef } from 'react';
import { Text as NativeText, TextProps, useWindowDimensions } from 'react-native';

// Recreate only the native text node when Dynamic Type changes. Some Fabric
// layouts otherwise keep old glyph measurements until the screen is reopened.
// Screens and inputs stay mounted, preserving navigation, focus, and drafts.
export const Text = forwardRef<NativeText, TextProps>(function Text(props, ref) {
  const { fontScale } = useWindowDimensions();
  return <NativeText key={fontScale} ref={ref} {...props} />;
});
