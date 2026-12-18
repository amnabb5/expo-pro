import React from "react";
import Svg, {
  Circle,
  G,
  Line,
  Path,
  Rect,
} from "react-native-svg";

/**
 * Custom thin-stroke icon set (1.7 px, round caps) - SF Symbol feel without
 * any emoji or filled default icons. All 24x24, stroke currentColor.
 */
type IconProps = {
  size?: number;
  color?: string;
};

function make(render: (props: IconProps) => React.ReactNode) {
  return function Icon({ size = 22, color = "#F2F2F5" }: IconProps) {
    return (
      <Svg width={size} height={size} viewBox="0 0 24 24" fill="none">
        <G stroke={color} strokeWidth={1.7} strokeLinecap="round" strokeLinejoin="round">
          {render({ size, color })}
        </G>
      </Svg>
    );
  };
}

export const IconPlus = make(() => (
  <>
    <Line x1="12" y1="5" x2="12" y2="19" />
    <Line x1="5" y1="12" x2="19" y2="12" />
  </>
));

export const IconChevronRight = make(() => <Path d="M9 6l6 6-6 6" />);
export const IconChevronLeft = make(() => <Path d="M15 6l-6 6 6 6" />);
export const IconX = make(() => (
  <>
    <Line x1="6" y1="6" x2="18" y2="18" />
    <Line x1="18" y1="6" x2="6" y2="18" />
  </>
));
export const IconCheck = make(() => <Path d="M5 13l4 4L19 7" />);

export const IconWarn = make(() => (
  <>
    <Path d="M12 4.5L2.8 20h18.4L12 4.5z" />
    <Line x1="12" y1="10" x2="12" y2="14.5" />
    <Line x1="12" y1="17" x2="12" y2="17.01" />
  </>
));

export const IconWifi = make(() => (
  <>
    <Path d="M3 9.5c5.2-4.9 12.8-4.9 18 0" />
    <Path d="M6.2 13c3.4-3.2 8.2-3.2 11.6 0" />
    <Path d="M9.4 16.3c1.6-1.4 3.6-1.4 5.2 0" />
    <Line x1="12" y1="19.4" x2="12" y2="19.41" />
  </>
));

export const IconShare = make(() => (
  <>
    <Path d="M12 14V3.5" />
    <Path d="M8 7l4-3.5L16 7" />
    <Path d="M5 11.5V19a1 1 0 001 1h12a1 1 0 001-1v-7.5" />
  </>
));

export const IconRecord = make(() => <Circle cx="12" cy="12" r="7.2" />);
export const IconStop = make(() => <Rect x="8" y="8" width="8" height="8" rx="1.5" />);

export const IconFolder = make(() => (
  <Path d="M3.5 7.8c0-1 .8-1.8 1.8-1.8h4.2l2 2h7.2c1 0 1.8.8 1.8 1.8v8.2c0 1-.8 1.8-1.8 1.8H5.3c-1 0-1.8-.8-1.8-1.8V7.8z" />
));

export const IconTrash = make(() => (
  <>
    <Line x1="4.5" y1="7" x2="19.5" y2="7" />
    <Path d="M9.5 7V5.2c0-.4.3-.7.7-.7h3.6c.4 0 .7.3.7.7V7" />
    <Path d="M6.5 7l.9 12.4c0 .6.5 1.1 1.1 1.1h7c.6 0 1.1-.5 1.1-1.1L17.5 7" />
    <Line x1="10" y1="10.5" x2="10" y2="17" />
    <Line x1="14" y1="10.5" x2="14" y2="17" />
  </>
));

export const IconPencil = make(() => (
  <>
    <Path d="M4.5 19.5l.9-3.6L16.7 4.6a1.9 1.9 0 012.7 0l.1.1a1.9 1.9 0 010 2.7L8.1 18.6l-3.6.9z" />
    <Line x1="15.5" y1="5.8" x2="18.2" y2="8.5" />
  </>
));

export const IconDepth = make(() => (
  <>
    <Path d="M12 4l8 4-8 4-8-4 8-4z" />
    <Path d="M4 12l8 4 8-4" />
    <Path d="M4 16l8 4 8-4" />
  </>
));

export const IconPose = make(() => (
  <>
    <Circle cx="12" cy="12" r="6.2" />
    <Line x1="12" y1="3" x2="12" y2="6.2" />
    <Line x1="12" y1="17.8" x2="12" y2="21" />
    <Line x1="3" y1="12" x2="6.2" y2="12" />
    <Line x1="17.8" y1="12" x2="21" y2="12" />
  </>
));

export const IconVideo = make(() => (
  <>
    <Rect x="3" y="7" width="12.5" height="10" rx="2" />
    <Path d="M15.5 12.5L21 9v6l-5.5-2.5z" />
  </>
));

export const IconClock = make(() => (
  <>
    <Circle cx="12" cy="12" r="8" />
    <Path d="M12 8v4.5l3 2" />
  </>
));

export const IconThermal = make(() => (
  <>
    <Path d="M10 13.8V5a2 2 0 014 0v8.8a4.2 4.2 0 11-4 0z" />
    <Line x1="12" y1="12" x2="12" y2="16.5" />
  </>
));

export const IconDots = make(() => (
  <>
    <Circle cx="5" cy="12" r="1" fill="#F2F2F5" strokeWidth={0} />
    <Circle cx="12" cy="12" r="1" fill="#F2F2F5" strokeWidth={0} />
    <Circle cx="19" cy="12" r="1" fill="#F2F2F5" strokeWidth={0} />
  </>
));

export const IconActivity = make(() => (
  <Path d="M3 12.5h3.5l2.5-6 5 12 2.5-6H21" />
));

export const IconImage = make(() => (
  <>
    <Rect x="3.5" y="5" width="17" height="14" rx="2" />
    <Circle cx="9" cy="10" r="1.6" />
    <Path d="M4.5 17.5l4.5-4.5 3.5 3.5 2.5-2.5 4.5 4.5" />
  </>
));

export const IconZip = make(() => (
  <>
    <Path d="M6 3.5h12c.6 0 1 .4 1 1v15c0 .6-.4 1-1 1H6c-.6 0-1-.4-1-1v-15c0-.6.4-1 1-1z" />
    <Line x1="12" y1="5" x2="12" y2="6.5" />
    <Line x1="12" y1="8.5" x2="12" y2="10" />
    <Line x1="12" y1="12" x2="12" y2="13.5" />
    <Line x1="12" y1="15.5" x2="12" y2="19.5" />
  </>
));

export const IconStorage = make(() => (
  <>
    <Rect x="3.5" y="4.5" width="17" height="6" rx="1.5" />
    <Rect x="3.5" y="13.5" width="17" height="6" rx="1.5" />
    <Line x1="7" y1="7.5" x2="7.01" y2="7.5" />
    <Line x1="7" y1="16.5" x2="7.01" y2="16.5" />
  </>
));

export const IconGauge = make(() => (
  <>
    <Path d="M4.5 14.5a8 8 0 1115.4-.4" />
    <Line x1="12" y1="13.5" x2="16" y2="9" />
  </>
));
