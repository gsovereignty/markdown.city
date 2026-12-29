/** Escapes a string as a JSON string literal, matching JSON.stringify/Swift/Kotlin escaping. */
export function escapeJsonString(value: string): string {
  let out = '"';
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i);
    switch (code) {
      case 0x22:
        out += '\\"';
        break;
      case 0x5c:
        out += "\\\\";
        break;
      case 0x08:
        out += "\\b";
        break;
      case 0x0c:
        out += "\\f";
        break;
      case 0x0a:
        out += "\\n";
        break;
      case 0x0d:
        out += "\\r";
        break;
      case 0x09:
        out += "\\t";
        break;
      default:
        if (code < 0x20) {
          out += "\\u" + code.toString(16).padStart(4, "0");
        } else {
          out += value[i];
        }
    }
  }
  out += '"';
  return out;
}

export function jsonStringArray(values: string[]): string {
  return "[" + values.map(escapeJsonString).join(",") + "]";
}

export function jsonTags(tags: string[][]): string {
  return "[" + tags.map(jsonStringArray).join(",") + "]";
}

export function jsonNumber(n: number): string {
  return String(n);
}
