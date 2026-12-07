package io.mamahuhu.ion.android

data class TerminalAppearance(
    val theme: String,
    val fontSize: Float,
    val palette: String,
    val cursor: String,
    val blink: Boolean,
) {
    fun validate() {
        require(
            theme in setOf("terminal", "system", "light", "dark") &&
                fontSize in 9f..32f &&
                palette in setOf("dark", "light", "navy") &&
                cursor in setOf("block", "bar", "underline")
        )
    }
}
