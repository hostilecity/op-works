# Files the console generates (P2-GENERATED, FR-2.4, ADR 0004): one per instance, instance_<name>.tf in its project's
# Terraform root. Each carries a header saying so and a checksum of its body. The console overwrites or deletes only a
# file whose checksum still matches, never one edited by hand or one it didn't generate, and shows the difference.
module Generated
end
