-- Trimmed fixture standing in for Omarchy's default bindings (for conflict detection tests).
o.bind("SUPER + SPACE", "Launch apps", { menu = "root" })
o.bind("SUPER + K", "Keybindings", { menu = "learn.keybindings" })
o.bind("SUPER + SHIFT + B", "Browser", { omarchy = "browser" })
o.bind("SUPER + SHIFT + CTRL + A", "Agent", "omarchy-agent --pick")
o.bind("SUPER + CTRL + X", "Agents", { panel = "omarchy.agents" })
-- o.bind("SUPER + SHIFT + K", "commented out, must not count", "true")
