# The platform project's own non-secret values (ADR 0012).

# The Packer image the console VM was created from, as recorded in its state. Never edit it: the vSphere provider treats
# a different path as a new VM (ForceNew), so a plan would destroy and recreate it, and the console's database with it.
console_image_ovf = "/Users/ryantulino/Projects/op-works/images/output/debian13-2026-11-25-0240/debian13-2026-11-25-0240.ova"
