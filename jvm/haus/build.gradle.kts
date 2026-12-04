// The Java core: no dependencies at run time.
plugins {
    `java-library`
}

dependencies {
    testImplementation(platform("org.junit:junit-bom:6.1.3"))
    testImplementation("org.junit.jupiter:junit-jupiter")
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")
}

// The official packages, built in (spec/packages.md §3): the manifests and schemas of
// extensions/ at the version this library ships, as resources of org.hausfmt.HausPackage.
val officialPackages by tasks.registering(Copy::class) {
    for (name in listOf("money", "geo", "uuid")) {
        from(rootDir.parentFile.resolve("extensions/$name")) {
            include("package.haus", "schema.haus")
            into("org/hausfmt/official/$name")
        }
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
        includeTestsMatching("org.hausfmt.RuleDepthTest")
    }
}

tasks.test {
    dependsOn(smallStackTest)
}
