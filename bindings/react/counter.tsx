import { useState } from "react";
import { App, Box, Row, Text, Spacer, Progress, Spinner, useKey, useApp } from "tidal-kit-react";

export function Counter() {
  const [level, setLevel] = useState(40);
  const { stop } = useApp();
  useKey(key => {
    if (key.text === "q" || key.code === "escape") stop();
    if (key.code === "right") setLevel(n => Math.min(100, n + 5));
    if (key.code === "left") setLevel(n => Math.max(0, n - 5));
  });

  return (
    <Box padding={1} gap={1} border={0x69e1e5}>
      <Row height={1} gap={1}>
        <Spinner variant="wave" fg={0x69e1e5} />
        <Text>音量</Text>
        <Spacer />
        <Text>{level}%</Text>
      </Row>
      <Progress value={level / 100} fg={0x69e1e5} />
      <Text fg={0x959fbc}>← →  調整    q  終了</Text>
    </Box>
  );
}

await App.render(<Counter />);
