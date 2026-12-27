// The Java core: no dependencies at run time.
plugins {
    `java-library`
}

dependencies {
    testImplementation(platform("org.junit:junit-bom:6.1.3"))
    testImplementation("org.junit.jupiter:junit-jupiter")
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")
}

// The official packages and the standard modules, built in (spec/packages.md §3, spec §13.2):
// the manifests and schemas of extensions/, and the schemas of spec/std/, at the version this
// library ships, as resources of org.hausfmt.HausPackage and org.hausfmt.StdModules.
val officialPackages by tasks.registering(Copy::class) {
    for (name in listOf("money", "geo", "net")) {
        from(rootDir.parentFile.resolve("extensions/$name")) {
            include("package.haus", "schema.haus")
            into("org/hausfmt/official/$name")
        }
    }
    from(rootDir.parentFile.resolve("spec/std")) {
        include("time.schema.haus", "uuid.schema.haus")
        into("org/hausfmt/std")
    }
    into(layout.buildDirectory.dir("generated/official"))
}

sourceSets.main {
    resources.srcDir(officialPackages)
}

// The paths that recurse once per level, at the supported depth on a 512 KiB thread (spec §7),
// interpreted: the interpreter's frames are the largest.
val smallStackTest by tasks.registering(Test::class) {
    description = "Runs the small-stack depth tests with -Xint."
    testClassesDirs = sourceSets.test.get().output.classesDirs
    classpath = sourceSets.test.get().runtimeClasspath
    jvmArgs("-Xint")
    filter {
        includeTestsMatching("org.hausfmt.SmallStackTest")
        includeTestsMatching("org.hausfmt.SchemaDepthTest")
        includeTestsMatching("org.hausfmt.JsonDepthTest")
        includeTestsMatching("org.hausfmt.RuleDepthTest")
    }
}

tasks.test {
    dependsOn(smallStackTest)
}
