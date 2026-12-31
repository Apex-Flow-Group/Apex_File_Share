/// [text] keeps its own left-to-right order inside a line of either direction.
String isolateLtr(String text) =>
    '${String.fromCharCode(0x2066)}$text${String.fromCharCode(0x2069)}';
