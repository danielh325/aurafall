package local.aurafall.phone

/** How large something of the live screen is, as chosen on this phone. [scroll]: what a tap moves the Mac's window by, in its pixels. [text]: of the captions, in sp. */
enum class LiveSize(val title: Int, val scroll: Int, val text: Int) {
    SMALL(R.string.size_small, 120, 14), MEDIUM(R.string.size_medium, 250, 17), LARGE(R.string.size_large, 500, 22);
    companion object { fun of(name: String?) = entries.firstOrNull { it.name == name } ?: MEDIUM }
}
