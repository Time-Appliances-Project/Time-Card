import React, {createElement} from 'react';
const svg = (tag:string) => ({onPress, children, ...props}:any) =>
  createElement(tag, {...props, onClick:onPress},children);
export default svg('svg');
export const Circle=svg('circle'), Line=svg('line'), Path=svg('path'), Text=svg('text'),
  Rect=svg('rect'), G=svg('g'), Polyline=svg('polyline'), Defs=svg('defs'),
  Stop=svg('stop'), LinearGradient=svg('linearGradient');
