#!/usr/bin/env python3
"""Fix corrupted LP DisclosureGroup region."""
filepath = '/Users/leleli/Downloads/Xcode/WaveStudio/Oscope/OscopeMainView.swift'

with open(filepath, 'r') as f:
    content = f.read()

# Find the VStack close brace followed by blank lines and the HP toggle
search = '                            }\n\n\n                            HStack {\n                                Toggle(isOn: $audio.highPassInverseEnabled)'
idx = content.find(search)
if idx == -1:
    print("ERR: pattern not found")
    exit(1)

# Position right after the VStack closing '}'
end_of_vstack_close = idx + len('                            }')
print(f"VStack close at byte {end_of_vstack_close}")

# Find the label marker
label_marker = '                        } label: {\n                            HStack(spacing: 10) {\n                                Text("低通")'
idx_label = content.find(label_marker)
if idx_label == -1:
    print("ERR: label marker not found")
    exit(1)

print(f"Label at byte {idx_label}")

removal_start = end_of_vstack_close  # right after VStack close
removal_end = idx_label              # at label marker start

to_remove = content[removal_start:removal_end]
print(f"Removing {removal_end - removal_start} bytes")
print(f"Starts with: {repr(to_remove[:60])}")
print(f"Ends with: {repr(to_remove[-60:])}")

# The correct LP inverse toggle block
lp_toggle = """\n
                            HStack {
                                Toggle(isOn: $audio.lowPassInverseEnabled) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.uturn.backward")
                                            .foregroundStyle(.secondary)
                                            .imageScale(.small)
                                        Text("低通反向")
                                            .font(.callout)
                                    }
                                }
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                Spacer()
                                Text("抵消外部低通滤波器")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
"""

new_content = content[:removal_start] + lp_toggle + content[removal_end:]

with open(filepath, 'w') as f:
    f.write(new_content)

print("OK: file written successfully")
