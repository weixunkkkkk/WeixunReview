// Both review surfaces draw the same normalized marks.
function drawShape(g, s, w, h, lineScale = 1) {
  g.save();
  g.strokeStyle = s.color;
  g.fillStyle = s.color;
  g.lineWidth = 3 * lineScale;
  g.lineCap = "round";
  g.lineJoin = "round";

  if (s.type === "rect") {
    const x = Math.min(s.x1, s.x2) * w, y = Math.min(s.y1, s.y2) * h;
    const rw = Math.abs(s.x2 - s.x1) * w, rh = Math.abs(s.y2 - s.y1) * h;
    g.fillStyle = s.color + "22";
    g.fillRect(x, y, rw, rh);
    g.strokeRect(x, y, rw, rh);
  } else if (s.type === "circle") {
    const cx = ((s.x1 + s.x2) / 2) * w, cy = ((s.y1 + s.y2) / 2) * h;
    const rx = Math.abs(s.x2 - s.x1) * w / 2, ry = Math.abs(s.y2 - s.y1) * h / 2;
    g.beginPath();
    g.ellipse(cx, cy, Math.max(2, rx), Math.max(2, ry), 0, 0, Math.PI * 2);
    g.fillStyle = s.color + "1c";
    g.fill();
    g.stroke();
  } else if (s.type === "arrow") {
    const x1 = s.x1 * w, y1 = s.y1 * h, x2 = s.x2 * w, y2 = s.y2 * h;
    g.beginPath(); g.moveTo(x1, y1); g.lineTo(x2, y2); g.stroke();
    const ang = Math.atan2(y2 - y1, x2 - x1);
    const head = 15 * lineScale;
    g.beginPath();
    g.moveTo(x2, y2);
    g.lineTo(x2 - head * Math.cos(ang - 0.45), y2 - head * Math.sin(ang - 0.45));
    g.lineTo(x2 - head * Math.cos(ang + 0.45), y2 - head * Math.sin(ang + 0.45));
    g.closePath();
    g.fill();
  } else if (s.type === "pen" && s.points && s.points.length > 1) {
    g.beginPath();
    g.moveTo(s.points[0].x * w, s.points[0].y * h);
    for (let i = 1; i < s.points.length; i++) g.lineTo(s.points[i].x * w, s.points[i].y * h);
    g.stroke();
  }
  g.restore();
}

function reviewKind(text,hasMarks,defaultKind){
  const rules=[
    [/隐私|打码|马赛克|车牌|手机号|身份证|遮住姓名/, "隐私打码"],
    [/BGM|音量|音效|降噪|配乐|背景音乐|爆音|人声|底噪/i, "音频/配音/BGM"],
    [/删掉|删句|剪掉|删这|删除这段|剪短|啰嗦|节奏|停顿|冗长|卡点/, "剪辑/节奏时长"],
    [/错字|错别字|字幕|口播|说错|漏字|打错|别字|标点/, "修改文字/字幕"]
  ];
  return hasMarks ? defaultKind : rules.find(([re])=>re.test(text))?.[1] || defaultKind;
}
